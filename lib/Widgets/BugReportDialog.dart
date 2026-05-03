import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../main.dart';
import '../services/bug_report/bug_report_service.dart';

/// A premium-styled dialog for reporting bugs.
///
/// Auto-populates user info (email, role, branches) from [UserScopeService].
/// Collects title, description, priority, category, and optional steps.
class BugReportDialog extends StatefulWidget {
  final ScrollController? scrollController;

  const BugReportDialog({super.key, this.scrollController});

  /// Show the dialog as a modal bottom sheet (mobile) or dialog (desktop).
  static Future<void> show(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    if (screenWidth >= 800) {
      return showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          insetPadding: const EdgeInsets.all(40),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
            child: const BugReportDialog(),
          ),
        ),
      );
    }
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        minChildSize: 0.5,
        builder: (_, scrollController) => Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: BugReportDialog(scrollController: scrollController),
        ),
      ),
    );
  }

  @override
  State<BugReportDialog> createState() => _BugReportDialogState();
}

class _BugReportDialogState extends State<BugReportDialog> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _stepsController = TextEditingController();

  String _selectedPriority = 'medium';
  String _selectedCategory = 'other';
  bool _isSubmitting = false;
  bool _isSubmitted = false;

  static const List<_ChipOption> _priorities = [
    _ChipOption('low', 'Low', Icons.arrow_downward, Color(0xFF4CAF50)),
    _ChipOption('medium', 'Medium', Icons.remove, Color(0xFFFFA726)),
    _ChipOption('high', 'High', Icons.arrow_upward, Color(0xFFEF5350)),
    _ChipOption('critical', 'Critical', Icons.error, Color(0xFFD32F2F)),
  ];

  static const List<_ChipOption> _categories = [
    _ChipOption('ui', 'UI Bug', Icons.palette_outlined, Color(0xFF7C4DFF)),
    _ChipOption('crash', 'Crash', Icons.warning_amber, Color(0xFFEF5350)),
    _ChipOption('data', 'Data Issue', Icons.storage, Color(0xFF42A5F5)),
    _ChipOption(
        'performance', 'Slow/Lag', Icons.speed, Color(0xFFFFA726)),
    _ChipOption('other', 'Other', Icons.help_outline, Color(0xFF78909C)),
  ];

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _stepsController.dispose();
    super.dispose();
  }

  Future<void> _submitReport() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSubmitting = true);

    try {
      final userScope = context.read<UserScopeService>();
      await BugReportService().submitReport(
        title: _titleController.text,
        description: _descriptionController.text,
        priority: _selectedPriority,
        category: _selectedCategory,
        stepsToReproduce: _stepsController.text.isNotEmpty
            ? _stepsController.text
            : null,
        reportedBy: userScope.userIdentifier,
        role: userScope.role,
        branchIds: userScope.branchIds,
      );

      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _isSubmitted = true;
        });

        // Auto-close after showing success
        Future.delayed(const Duration(seconds: 2), () {
          if (mounted) Navigator.of(context).pop();
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSubmitting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to submit report: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    if (_isSubmitted) {
      return _buildSuccessView(theme);
    }

    return Form(
      key: _formKey,
      child: Column(
        children: [
          // ── Header ──
          _buildHeader(theme, isDark),

          // ── Form Body ──
          Expanded(
            child: ListView(
              controller: widget.scrollController,
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              children: [
                // Title
                _buildLabel('Bug Title', isRequired: true),
                const SizedBox(height: 6),
                TextFormField(
                  controller: _titleController,
                  decoration: _inputDecoration(
                    hint: 'e.g. "Button not responding on Orders page"',
                    icon: Icons.title,
                  ),
                  maxLength: 100,
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Title is required' : null,
                ),
                const SizedBox(height: 16),

                // Description
                _buildLabel('Description', isRequired: true),
                const SizedBox(height: 6),
                TextFormField(
                  controller: _descriptionController,
                  decoration: _inputDecoration(
                    hint: 'Describe what happened...',
                    icon: Icons.description_outlined,
                  ),
                  maxLines: 4,
                  minLines: 3,
                  maxLength: 1000,
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Description is required' : null,
                ),
                const SizedBox(height: 16),

                // Priority
                _buildLabel('Priority'),
                const SizedBox(height: 8),
                _buildChipSelector(
                  options: _priorities,
                  selected: _selectedPriority,
                  onSelected: (id) => setState(() => _selectedPriority = id),
                ),
                const SizedBox(height: 16),

                // Category
                _buildLabel('Category'),
                const SizedBox(height: 8),
                _buildChipSelector(
                  options: _categories,
                  selected: _selectedCategory,
                  onSelected: (id) => setState(() => _selectedCategory = id),
                ),
                const SizedBox(height: 16),

                // Steps to reproduce (optional)
                _buildLabel('Steps to Reproduce', isOptional: true),
                const SizedBox(height: 6),
                TextFormField(
                  controller: _stepsController,
                  decoration: _inputDecoration(
                    hint: '1. Go to Orders page\n2. Click the assign button\n3. ...',
                    icon: Icons.format_list_numbered,
                  ),
                  maxLines: 4,
                  minLines: 2,
                  maxLength: 500,
                ),
                const SizedBox(height: 8),

                // Info note
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.white.withOpacity(0.04)
                        : Colors.blue.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isDark
                          ? Colors.white12
                          : Colors.blue.withOpacity(0.15),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 18,
                        color: isDark ? Colors.white60 : Colors.blue[700],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Device info, app version, and your account details will be auto-attached.',
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark ? Colors.white60 : Colors.blue[700],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Submit button
                _buildSubmitButton(theme),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(ThemeData theme, bool isDark) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: theme.dividerColor),
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFEF5350), Color(0xFFD32F2F)],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.bug_report, color: Colors.white, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Report a Bug',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: theme.textTheme.bodyLarge?.color,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Help us improve by reporting issues',
                  style: TextStyle(
                    fontSize: 13,
                    color: theme.textTheme.bodySmall?.color,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.close, color: theme.iconTheme.color),
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  Widget _buildLabel(String text, {bool isRequired = false, bool isOptional = false}) {
    return Row(
      children: [
        Text(
          text,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: Theme.of(context).textTheme.bodyLarge?.color,
          ),
        ),
        if (isRequired)
          const Text(' *', style: TextStyle(color: Colors.red, fontSize: 14)),
        if (isOptional)
          Text(
            '  (optional)',
            style: TextStyle(
              color: Theme.of(context).textTheme.bodySmall?.color,
              fontSize: 12,
              fontStyle: FontStyle.italic,
            ),
          ),
      ],
    );
  }

  InputDecoration _inputDecoration({required String hint, required IconData icon}) {
    return InputDecoration(
      hintText: hint,
      prefixIcon: Icon(icon, size: 20),
      counterText: '',
    );
  }

  Widget _buildChipSelector({
    required List<_ChipOption> options,
    required String selected,
    required ValueChanged<String> onSelected,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options.map((option) {
        final isActive = selected == option.id;
        return FilterChip(
          selected: isActive,
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                option.icon,
                size: 16,
                color: isActive ? Colors.white : option.color,
              ),
              const SizedBox(width: 6),
              Text(
                option.label,
                style: TextStyle(
                  color: isActive ? Colors.white : null,
                  fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          selectedColor: option.color,
          backgroundColor: option.color.withOpacity(0.08),
          side: BorderSide(
            color: isActive ? option.color : option.color.withOpacity(0.3),
          ),
          showCheckmark: false,
          onSelected: (_) => onSelected(option.id),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        );
      }).toList(),
    );
  }

  Widget _buildSubmitButton(ThemeData theme) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: ElevatedButton(
        onPressed: _isSubmitting ? null : _submitReport,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFFD32F2F),
          foregroundColor: Colors.white,
          disabledBackgroundColor: Colors.grey[400],
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          elevation: 0,
        ),
        child: _isSubmitting
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white,
                ),
              )
            : const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.send_rounded, size: 20),
                  SizedBox(width: 10),
                  Text(
                    'Submit Report',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildSuccessView(ThemeData theme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.green.withOpacity(0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.check_circle,
                color: Colors.green,
                size: 64,
              ),
            ),
            const SizedBox(height: 24),
            Text(
              'Bug Report Submitted!',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: theme.textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Thank you for helping us improve.\nWe\'ll look into this shortly.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: theme.textTheme.bodySmall?.color,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChipOption {
  final String id;
  final String label;
  final IconData icon;
  final Color color;

  const _ChipOption(this.id, this.label, this.icon, this.color);
}
