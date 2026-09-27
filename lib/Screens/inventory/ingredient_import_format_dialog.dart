import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../services/inventory/excel_import_service.dart';

Future<IngredientImportCommitResult?> showIngredientImportDialog(
  BuildContext context, {
  required ExcelImportService service,
  required String branchId,
}) {
  return showDialog<IngredientImportCommitResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _IngredientImportDialog(
      service: service,
      branchId: branchId,
    ),
  );
}

class _IngredientImportDialog extends StatefulWidget {
  final ExcelImportService service;
  final String branchId;

  const _IngredientImportDialog({
    required this.service,
    required this.branchId,
  });

  @override
  State<_IngredientImportDialog> createState() =>
      _IngredientImportDialogState();
}

class _IngredientImportDialogState extends State<_IngredientImportDialog> {
  IngredientImportPickedFile? _pickedFile;
  IngredientImportPreview? _preview;
  IngredientImportCommitResult? _result;
  String _progress = '';
  String? _error;
  bool _busy = false;

  Future<void> _downloadSample() async {
    await _runBusy('Preparing sample workbook', () async {
      final bytes = await widget.service.buildSampleWorkbookBytes();
      await _saveExcel(
        name: 'ingredient_import_sample',
        bytes: bytes,
      );
      _progress = 'Sample Excel downloaded';
    });
  }

  Future<void> _chooseAndPreview() async {
    await _runBusy('Choose ingredient file', () async {
      final picked = await widget.service.pickIngredientImportFile();
      if (picked == null) {
        _progress = 'File selection cancelled';
        return;
      }
      _pickedFile = picked;
      _preview = null;
      _result = null;
      _preview = await widget.service.previewIngredientImport(
        file: picked,
        branchId: widget.branchId,
        onProgress: _setProgress,
      );
      _progress = _preview!.canCommit
          ? 'Preview ready. Review and confirm import.'
          : 'Preview found errors. Fix the file and upload again.';
    });
  }

  Future<void> _downloadErrors() async {
    final preview = _preview;
    if (preview == null) return;
    await _runBusy('Preparing validation CSV', () async {
      await widget.service.downloadValidationErrors(preview);
      _progress = 'Validation error CSV downloaded';
    });
  }

  Future<void> _confirmImport() async {
    final preview = _preview;
    if (preview == null || !preview.canCommit) return;
    await _runBusy('Importing ingredients', () async {
      _result = await widget.service.commitIngredientImport(
        preview,
        onProgress: _setProgress,
      );
      _progress = 'Ingredient import complete';
    });
  }

  Future<void> _saveExcel({
    required String name,
    required Uint8List bytes,
  }) {
    return FileSaver.instance.saveFile(
      name: name,
      bytes: bytes,
      fileExtension: 'xlsx',
      mimeType: MimeType.microsoftExcel,
    );
  }

  Future<void> _runBusy(
    String initialProgress,
    Future<void> Function() action,
  ) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = initialProgress;
    });
    try {
      await action();
    } catch (error, stackTrace) {
      debugPrint('Ingredient import dialog error: $error\n$stackTrace');
      if (mounted) {
        setState(() => _error = _friendlyError(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setProgress(String message) {
    if (!mounted) return;
    setState(() => _progress = message);
  }

  String _friendlyError(Object error) {
    if (error is FormatException) {
      return error.message;
    }
    if (error is StateError) {
      return error.message;
    }
    final text = error.toString().toLowerCase();
    if (text.contains('network') || text.contains('unavailable')) {
      return 'Import needs a stable internet connection. Check the connection and try again.';
    }
    if (text.contains('permission') || text.contains('denied')) {
      return 'You do not have permission to import ingredients for this branch.';
    }
    return 'Ingredient import could not continue. Check the file and try again.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final preview = _preview;
    final result = _result;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 22, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      title: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.upload_file_rounded,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Bulk Upload Ingredients'),
                SizedBox(height: 3),
                Text(
                  'Download sample, validate, preview, then import.',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: (MediaQuery.sizeOf(context).width - 48).clamp(320.0, 760.0),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight:
                (MediaQuery.sizeOf(context).height * 0.82).clamp(350.0, 620.0),
          ),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildSteps(theme),
                const SizedBox(height: 14),
                _buildActionStrip(theme),
                if (_busy || _progress.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _buildProgress(theme),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  _buildNotice(
                    theme,
                    icon: Icons.error_outline,
                    title: 'Import needs attention',
                    message: _error!,
                    color: theme.colorScheme.error,
                  ),
                ],
                if (preview != null) ...[
                  const SizedBox(height: 16),
                  _buildPreview(theme, preview),
                ],
                if (result != null) ...[
                  const SizedBox(height: 16),
                  _buildResult(theme, result),
                ],
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(_result),
          child: Text(result == null ? 'Close' : 'Done'),
        ),
        if (preview != null && preview.issues.isNotEmpty)
          OutlinedButton.icon(
            onPressed: _busy ? null : _downloadErrors,
            icon: const Icon(Icons.download_rounded),
            label: const Text('Download Errors'),
          ),
        FilledButton.icon(
          onPressed:
              _busy || preview == null || !preview.canCommit || result != null
                  ? null
                  : _confirmImport,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check_circle_outline),
          label: const Text('Confirm Import'),
        ),
      ],
    );
  }

  Widget _buildSteps(ThemeData theme) {
    final steps = const [
      ('1', 'Download sample Excel'),
      ('2', 'Fill one ingredient per row'),
      ('3', 'Choose file and validate'),
      ('4', 'Review preview and import'),
    ];
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: steps
          .map(
            (step) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.dividerColor),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 12,
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    child: Text(step.$1, style: const TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 8),
                  Text(step.$2, style: const TextStyle(fontSize: 13)),
                ],
              ),
            ),
          )
          .toList(),
    );
  }

  Widget _buildActionStrip(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border:
            Border.all(color: theme.colorScheme.primary.withValues(alpha: 0.2)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton.icon(
            onPressed: _busy ? null : _downloadSample,
            icon: const Icon(Icons.file_download_outlined),
            label: const Text('Download Sample Excel'),
          ),
          FilledButton.icon(
            onPressed: _busy ? null : _chooseAndPreview,
            icon: const Icon(Icons.upload_file_rounded),
            label: Text(
                _pickedFile == null ? 'Choose File' : 'Choose Another File'),
          ),
          if (_pickedFile != null)
            Chip(
              avatar: const Icon(Icons.description_outlined, size: 18),
              label: Text(
                _pickedFile!.fileName,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildProgress(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          if (_busy) ...[
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
          ] else
            Icon(Icons.info_outline, color: theme.colorScheme.primary),
          Expanded(child: Text(_progress)),
        ],
      ),
    );
  }

  Widget _buildNotice(
    ThemeData theme, {
    required IconData icon,
    required String title,
    required String message,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(message),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview(ThemeData theme, IngredientImportPreview preview) {
    final errors = preview.issues.where((issue) => issue.isError).toList();
    final warnings = preview.issues.where((issue) => !issue.isError).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            _summaryChip(theme, 'Valid Rows', preview.validRows, Colors.green),
            _summaryChip(theme, 'To Create', preview.createCount, Colors.blue),
            _summaryChip(theme, 'To Update', preview.updateCount, Colors.teal),
            _summaryChip(theme, 'Errors', errors.length, Colors.red),
            _summaryChip(theme, 'Warnings', warnings.length, Colors.orange),
          ],
        ),
        const SizedBox(height: 12),
        if (errors.isNotEmpty)
          _buildIssueList(theme, 'Blocking Errors', errors, Colors.red),
        if (warnings.isNotEmpty) ...[
          if (errors.isNotEmpty) const SizedBox(height: 10),
          _buildIssueList(theme, 'Warnings', warnings, Colors.orange),
        ],
        const SizedBox(height: 12),
        _buildRowPreview(theme, preview),
      ],
    );
  }

  Widget _summaryChip(ThemeData theme, String label, int value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$value',
              style: TextStyle(
                  color: color, fontWeight: FontWeight.w900, fontSize: 18)),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _buildIssueList(
    ThemeData theme,
    String title,
    List<IngredientImportIssue> issues,
    Color color,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(color: color, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          ...issues.take(8).map(
                (issue) => Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Text(
                    'Row ${issue.rowNumber} • ${issue.field}: ${issue.message}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ),
          if (issues.length > 8)
            Text(
              '+ ${issues.length - 8} more. Download errors to review all.',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
        ],
      ),
    );
  }

  Widget _buildRowPreview(ThemeData theme, IngredientImportPreview preview) {
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            alignment: Alignment.centerLeft,
            child: const Text(
              'Preview Rows',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          const Divider(height: 1),
          ...preview.rows.take(8).map(
                (row) => ListTile(
                  dense: true,
                  leading: CircleAvatar(
                    radius: 14,
                    backgroundColor: row.hasBlockingErrors
                        ? Colors.red.withValues(alpha: 0.12)
                        : row.action == 'create'
                            ? Colors.blue.withValues(alpha: 0.12)
                            : Colors.teal.withValues(alpha: 0.12),
                    child: Icon(
                      row.hasBlockingErrors
                          ? Icons.error_outline
                          : row.action == 'create'
                              ? Icons.add
                              : Icons.edit,
                      size: 16,
                    ),
                  ),
                  title: Text(row.name),
                  subtitle: Text(
                      'Row ${row.rowNumber} • ${row.action.toUpperCase()}'),
                  trailing: row.issues.isEmpty
                      ? const Text('Ready')
                      : Text('${row.issues.length} issue(s)'),
                ),
              ),
          if (preview.rows.length > 8)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text('+ ${preview.rows.length - 8} more rows'),
            ),
        ],
      ),
    );
  }

  Widget _buildResult(ThemeData theme, IngredientImportCommitResult result) {
    return _buildNotice(
      theme,
      icon: Icons.check_circle_outline,
      title: 'Import Complete',
      message:
          '${result.createdCount} added, ${result.updatedCount} updated, ${result.skippedCount} skipped, ${result.failedCount} failed.',
      color: Colors.green,
    );
  }
}
