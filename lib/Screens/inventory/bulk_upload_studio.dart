import 'dart:typed_data';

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

  String? _fileName;
  Uint8List? _fileBytes;
  final List<BulkImportPickedImage> _pickedImages = [];

  BulkImportSessionPreview? _sessionPreview;
  BulkImportCommitResult? _commitResult;

  bool _busy = false;
  String _progressMessage = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.availableBranchIds.isNotEmpty) {
      _selectedBranchIds.addAll(widget.availableBranchIds);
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
    if (_fileBytes == null || _fileName == null) return;
    if (_selectedBranchIds.isEmpty) {
      _setError('Select at least one branch before parsing.');
      return;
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

  Future<void> _confirmAndCommit() async {
    if (_sessionPreview == null || !_sessionPreview!.canCommit) return;

    _setBusy(true, 'Committing import batch...');
    try {
      final res = await widget.service.commitImportSession(
        session: _sessionPreview!,
        onProgress: _setProgress,
      );

      setState(() {
        _commitResult = res;
        _currentStep = 2;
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
          // Branch selector
          Text('Select Target Branches (branchIds array)', style: TextStyle(fontWeight: FontWeight.bold, color: theme.colorScheme.primary)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: widget.availableBranchIds.map((bId) {
              final bName = widget.branchNames[bId] ?? bId;
              final isSel = _selectedBranchIds.contains(bId);
              return FilterChip(
                label: Text(bName),
                selected: isSel,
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
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(
                border: Border.all(color: theme.colorScheme.primary.withOpacity(0.4), width: 2),
                borderRadius: BorderRadius.circular(16),
                color: theme.colorScheme.primary.withOpacity(0.04),
              ),
              child: Column(
                children: [
                  Icon(Icons.folder_zip_rounded, size: 48, color: theme.colorScheme.primary),
                  const SizedBox(height: 12),
                  Text(
                    _fileName == null ? 'Click to Choose Import File (.zip, .xlsx, .csv)' : _fileName!,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  const Text('For text-only, upload an Excel file. To include images, upload a ZIP containing the Excel file + Images.', textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Action strip: Template & Upload Images
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _downloadSampleWorkbook,
                icon: const Icon(Icons.download_rounded),
                label: const Text('Download Multi-Sheet Template'),
              ),
              const Spacer(),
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
            children: [
              Chip(
                avatar: const Icon(Icons.check_circle, color: Colors.green, size: 18),
                label: Text('$totalValid Valid Rows', style: const TextStyle(fontWeight: FontWeight.bold)),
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
                          radius: 12,
                          backgroundColor: r.hasBlockingErrors
                              ? Colors.red.withOpacity(0.2)
                              : r.hasWarnings
                                  ? Colors.orange.withOpacity(0.2)
                                  : Colors.green.withOpacity(0.2),
                          child: Icon(
                            r.hasBlockingErrors
                                ? Icons.close
                                : r.hasWarnings
                                    ? Icons.priority_high
                                    : Icons.check,
                            size: 14,
                            color: r.hasBlockingErrors
                                ? Colors.red
                                : r.hasWarnings
                                    ? Colors.orange
                                    : Colors.green,
                          ),
                        ),
                        title: Text('Row ${r.rowNumber}: ${r.displayName} (${r.action.toUpperCase()})'),
                        subtitle: r.issues.isEmpty
                            ? const Text('Ready to commit', style: TextStyle(color: Colors.green))
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: r.issues.map((i) {
                                  return Text(
                                    '• [${i.field}] ${i.message}',
                                    style: TextStyle(
                                      color: i.isError ? Colors.red : Colors.orange,
                                      fontSize: 12,
                                    ),
                                  );
                                }).toList(),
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
            width: 480,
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
                if (res.imagesUploaded > 0)
                  _resultRow('Images Uploaded', '${res.imagesUploaded} files saved to Firebase Storage'),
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
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(_commitResult),
            child: Text(_currentStep == 2 ? 'Done' : 'Cancel'),
          ),
          if (_currentStep == 1)
            FilledButton.icon(
              onPressed: _busy || _sessionPreview == null || !_sessionPreview!.canCommit
                  ? null
                  : _confirmAndCommit,
              icon: const Icon(Icons.rocket_launch_rounded),
              label: const Text('Confirm & Commit Import'),
            ),
        ],
      ),
    );
  }
}
