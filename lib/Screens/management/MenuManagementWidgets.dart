import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart' as intl;
import 'package:provider/provider.dart';
import '../../main.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/TimeUtils.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../Widgets/app_form_components.dart';
import 'BranchManagement.dart';
import '../../Widgets/SafeDropdown.dart';
import '../../services/core/app_feature_service.dart';
import '../../services/core/feature_access_matrix.dart';
import '../../services/upload/image_upload_service.dart';
import '../../services/inventory/menu_item_stock_assessment_service.dart';
import '../../services/inventory/out_of_stock_resolver.dart';
import '../../services/core/branch_query_snapshot_helper.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/currency_formatter.dart';
import '../../constants.dart';
import '../../Widgets/AppCachedImage.dart';
import '../../utils/responsive_helper.dart';

String? _firstScopedBranch(UserScopeService userScope) {
  for (final id in userScope.branchIds) {
    final clean = id.trim();
    if (clean.isNotEmpty) return clean;
  }
  return null;
}

extension StringExtension on String {
  String capitalize() {
    if (isEmpty) return this;
    return "${this[0].toUpperCase()}${substring(1).toLowerCase()}";
  }
}

class CategoryCard extends StatelessWidget {
  final QueryDocumentSnapshot category;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const CategoryCard({
    super.key,
    required this.category,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final data = category.data() as Map<String, dynamic>;
    final isActive = data['isActive'] ?? false;
    final imageUrl = data['imageUrl'] as String? ?? '';
    final name = data['name'] ?? 'Unnamed Category';
    final nameAr = data['name_ar'] as String? ?? '';
    final sortOrder = data['sortOrder'] ?? '0';
    final branchIds = List<String>.from(data['branchIds'] ?? []);

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final cardBg = isDark ? const Color(0xFF1E1E2E) : Colors.white;
    final cardBorder = isDark ? const Color(0xFF2E2E5A) : Colors.grey.shade300;
    final textColor = isDark ? Colors.white : Colors.black87;
    final subtextColor = isDark ? const Color(0xFF94A3B8) : Colors.grey.shade600;

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _showCategoryDetails(context),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header Row
              Row(
                children: [
                  Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      color: primary.withValues(alpha: 0.1),
                    ),
                    child: AppCachedImage(
                      imageUrl: imageUrl,
                      width: 60,
                      height: 60,
                      borderRadius: BorderRadius.circular(16),
                      fallbackIcon: Icons.category_rounded,
                      fallbackColor: primary,
                      fallbackIconSize: 32,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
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
                                    name,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 18,
                                      color: textColor,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (nameAr.isNotEmpty)
                                    Text(
                                      nameAr,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w500,
                                        fontSize: 16,
                                        color: subtextColor,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textDirection: TextDirection.rtl,
                                    ),
                                ],
                              ),
                            ),
                            Transform.scale(
                              scale: 0.8,
                              child: Switch(
                                value: isActive,
                                onChanged: (value) async {
                                  try {
                                    await category.reference
                                        .update({'isActive': value});
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                              'Category status updated to ${value ? "Active" : "Inactive"}!'),
                                          backgroundColor: Colors.green,
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      showAppErrorDialog(context, e);
                                    }
                                  }
                                },
                                activeColor: Colors.green,
                                inactiveThumbColor: Colors.red,
                                inactiveTrackColor:
                                    Colors.red.withValues(alpha: 0.5),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Sort Order: $sortOrder',
                          style: TextStyle(color: subtextColor, fontSize: 12),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Branches: ${branchIds.length}',
                          style: TextStyle(color: subtextColor, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: isActive
                          ? Colors.green.withValues(alpha: 0.1)
                          : Colors.red.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: isActive
                            ? Colors.green.withValues(alpha: 0.3)
                            : Colors.red.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isActive
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          size: 16,
                          color: isActive ? Colors.green : Colors.red,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          isActive ? 'ACTIVE' : 'INACTIVE',
                          style: TextStyle(
                            color: isActive ? Colors.green : Colors.red,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      label: const Text('View Details'),
                      onPressed: () => _showCategoryDetails(context),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: primary,
                        side: BorderSide(
                            color: primary.withValues(alpha: 0.5)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                    onPressed: onEdit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 20),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.red.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          color: Colors.red),
                      onPressed: onDelete,
                      tooltip: 'Delete Category',
                      padding: const EdgeInsets.all(12),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showCategoryDetails(BuildContext context) {
    final data = category.data() as Map<String, dynamic>;
    final imageUrl = data['imageUrl'] as String?;
    final branchIds = data['branchIds'];
    final filterService = Provider.of<BranchFilterService>(context, listen: false);
    final branchIdsText =
        branchIds != null && branchIds is List && branchIds.isNotEmpty
            ? branchIds.map((id) {
                final bName = filterService.getBranchName(id.toString());
                return bName.isNotEmpty ? bName : id.toString();
              }).join(', ')
            : 'Not assigned';

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final dialogBg = isDark ? const Color(0xFF1E1E2E) : Colors.white;

    showDialog(
      context: context,
      builder: (context) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.transparent,
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.8,
            maxWidth: MediaQuery.of(context).size.width * 0.9,
          ),
          decoration: BoxDecoration(
            color: dialogBg,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.1),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 120,
                decoration: BoxDecoration(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                  gradient: LinearGradient(
                    colors: [
                      Colors.deepPurple.shade400,
                      Colors.deepPurple.shade600,
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Stack(
                  children: [
                    if (imageUrl?.isNotEmpty == true)
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(20)),
                          child: Image.network(
                            imageUrl!,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) =>
                                _buildDefaultHeader(),
                          ),
                        ),
                      )
                    else
                      _buildDefaultHeader(),
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: IconButton(
                          icon: const Icon(Icons.close_rounded,
                              color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                    ),
                    Positioned(
                      bottom: 16,
                      left: 20,
                      right: 20,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            data['name'] ?? 'Category Details',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                              shadows: [
                                Shadow(
                                  color: Colors.black54,
                                  blurRadius: 8,
                                ),
                              ],
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildEnhancedDetailSection(
                        context,
                        'Configuration',
                        Icons.settings_outlined,
                        [
                          _buildEnhancedDetailRow(
                            Icons.sort_rounded,
                            'Sort Order',
                            (data['sortOrder'] ?? 0).toString(),
                          ),
                          _buildEnhancedDetailRow(
                            Icons.business_outlined,
                            'Branches',
                            branchIdsText,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDefaultHeader() {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Colors.deepPurple.shade400,
            Colors.deepPurple.shade600,
          ],
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: const Center(
        child: Icon(Icons.category_rounded, color: Colors.white, size: 48),
      ),
    );
  }

  Widget _buildEnhancedDetailSection(
      BuildContext context, String title, IconData icon, List<Widget> children) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final sectionBg = isDark ? const Color(0xFF2D2D44) : Colors.grey[50];
    final sectionBorder = isDark ? const Color(0xFF3C3C5A) : Colors.grey[200]!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: primary, size: 18),
            ),
            const SizedBox(width: 12),
            Text(
              title,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: primary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: sectionBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: sectionBorder),
          ),
          child: Column(children: children),
        ),
      ],
    );
  }

  Widget _buildEnhancedDetailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.deepPurple.shade400),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: Text('$label:',
                style: const TextStyle(fontWeight: FontWeight.w500)),
          ),
          Expanded(
            flex: 3,
            child: Text(value,
                style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

class CategoryDialog extends StatefulWidget {
  final DocumentSnapshot? doc;
  const CategoryDialog({super.key, this.doc});

  @override
  State<CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<CategoryDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _nameController;
  late TextEditingController _nameArController;
  late TextEditingController _imageUrlController;
  late TextEditingController _sortOrderController;
  late bool _isActive;
  late List<String> _selectedBranchIds;
  bool _isLoading = false;
  bool _isUploadingImage = false;
  final ImageUploadService _imageUploadService = ImageUploadService();
  UploadedImageResult? _uploadedImageResult;

  bool get _isEdit => widget.doc != null;

  @override
  void initState() {
    super.initState();
    final data = widget.doc?.data() as Map<String, dynamic>? ?? {};

    _nameController = TextEditingController(text: data['name'] ?? '');
    _nameArController = TextEditingController(text: data['name_ar'] ?? '');
    _imageUrlController = TextEditingController(text: data['imageUrl'] ?? '');
    _sortOrderController =
        TextEditingController(text: (data['sortOrder'] ?? 0).toString());
    _isActive = data['isActive'] ?? true;
    _selectedBranchIds = List<String>.from(data['branchIds'] ?? []);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _nameArController.dispose();
    _imageUrlController.dispose();
    _sortOrderController.dispose();
    super.dispose();
  }

  Future<void> _uploadCategoryImage() async {
    if (_isUploadingImage || _isLoading) return;
    setState(() => _isUploadingImage = true);
    try {
      final result = await _imageUploadService.pickCompressAndUploadImage(
        context: context,
        storageFolder: 'menu_categories',
        filePrefix: _isEdit ? widget.doc!.id : _nameController.text.trim(),
        quality: 80,
        maxWidth: 1000,
        maxHeight: 1000,
        maxFileSizeBytes: 900 * 1024,
      );
      if (result == null || !mounted) return;
      setState(() {
        _uploadedImageResult = result;
        _imageUrlController.text = result.downloadUrl;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Image compressed and uploaded successfully.'),
          backgroundColor: context.appColors.success,
        ),
      );
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, Exception('Image upload failed. Please try again.'));
      }
    } finally {
      if (mounted) setState(() => _isUploadingImage = false);
    }
  }

  void _handleCategoryImageUrlChanged(String value) {
    if (_uploadedImageResult != null &&
        value.trim() != _uploadedImageResult!.downloadUrl) {
      _uploadedImageResult = null;
    }
    setState(() {});
  }

  void _applyCategoryImageFields(Map<String, dynamic> data) {
    final imageUrl = _imageUrlController.text.trim();
    if (_uploadedImageResult != null &&
        imageUrl == _uploadedImageResult!.downloadUrl) {
      data.addAll({
        'imageUrl': _uploadedImageResult!.downloadUrl,
        'imageStoragePath': _uploadedImageResult!.storagePath,
        'imageContentType': _uploadedImageResult!.contentType,
        'imageSizeBytes': _uploadedImageResult!.sizeBytes,
        'imageOriginalSizeBytes': _uploadedImageResult!.originalSizeBytes,
        'imageOriginalName': _uploadedImageResult!.originalName,
        'imageCompressed': _uploadedImageResult!.compressed,
        'imageMetadata': _uploadedImageResult!.toFirestore(),
        'imageUpdatedAt': FieldValue.serverTimestamp(),
      });
      return;
    }

    final originalData = widget.doc?.data() as Map<String, dynamic>? ?? {};
    final originalImageUrl = (originalData['imageUrl'] ?? '').toString();
    if (imageUrl.isEmpty || imageUrl != originalImageUrl) {
      data.addAll({
        'imageStoragePath': null,
        'imageContentType': null,
        'imageSizeBytes': null,
        'imageOriginalSizeBytes': null,
        'imageOriginalName': null,
        'imageCompressed': null,
        'imageMetadata': null,
        'imageUpdatedAt':
            imageUrl.isEmpty ? null : FieldValue.serverTimestamp(),
      });
    }
  }

  Future<void> _deletePreviousCategoryImageIfReplaced() async {
    final uploaded = _uploadedImageResult;
    if (uploaded == null) return;
    final originalData = widget.doc?.data() as Map<String, dynamic>? ?? {};
    final oldPath = (originalData['imageStoragePath'] ?? '').toString().trim();
    if (oldPath.isEmpty ||
        oldPath == uploaded.storagePath ||
        !oldPath.startsWith('menu_categories/')) {
      return;
    }
    await _imageUploadService.deleteImageByPath(oldPath);
  }

  Future<void> _saveCategory() async {
    if (!_formKey.currentState!.validate()) return;
    if (!mounted) return;

    setState(() => _isLoading = true);

    final userScope = context.read<UserScopeService>();
    final db = FirebaseFirestore.instance;

    final String name = _nameController.text.trim();
    final String nameAr = _nameArController.text.trim();
    final sortOrder = int.tryParse(_sortOrderController.text.trim()) ?? 0;
    if (sortOrder < 0) {
      showAppErrorDialog(context, Exception('Sort order cannot be negative.'));
      setState(() => _isLoading = false);
      return;
    }
    List<String> branchIdsToSave;

    if (userScope.isSuperAdmin) {
      branchIdsToSave = _selectedBranchIds;
      if (branchIdsToSave.isEmpty) {
        if (!mounted) return;
        showAppErrorDialog(
          context,
          Exception('Super Admins must select at least one branch.'),
        );
        setState(() => _isLoading = false);
        return;
      }
    } else {
      final branchId = _firstScopedBranch(userScope);
      if (branchId == null) {
        if (!mounted) return;
        showAppErrorDialog(context, Exception('No branch assigned'));
        setState(() => _isLoading = false);
        return;
      }
      branchIdsToSave = [branchId];
    }

    final data = {
      'name': name,
      'name_ar': nameAr,
      'imageUrl': _imageUrlController.text.trim(),
      'isActive': _isActive,
      'branchIds': branchIdsToSave,
      'sortOrder': sortOrder,
    };
    _applyCategoryImageFields(data);

    try {
      if (_isEdit) {
        await db.collection('menu_categories').doc(widget.doc!.id).update(data);
      } else {
        await db.collection('menu_categories').doc().set(data);
      }
      await _deletePreviousCategoryImageIfReplaced();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Category ${_isEdit ? 'updated' : 'added'}!'),
            backgroundColor: Colors.green));
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) {
        showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final isSuperAdmin = userScope.isSuperAdmin;
    final colors = context.appColors;

    final isLarge = ResponsiveHelper.isLargeWorkspace(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final safeHeight = screenHeight -
        MediaQuery.paddingOf(context).vertical -
        viewInsets.bottom -
        (isLarge ? 64 : 48);

    final maxDialogHeight = isLarge
        ? safeHeight.clamp(400.0, 920.0)
        : safeHeight.clamp(360.0, 850.0);
    final maxDialogWidth = isLarge ? 640.0 : 600.0;

    return SafeArea(
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.border),
        ),
        child: Container(
          width: maxDialogWidth,
          constraints: BoxConstraints(
            maxWidth: maxDialogWidth,
            maxHeight: maxDialogHeight,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 16, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _isEdit ? 'Edit Category' : 'Add Category',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: colors.primary,
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, size: 20, color: colors.textSecondary),
                      onPressed: () => Navigator.pop(context),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: colors.border),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextFormField(
                          controller: _nameController,
                          style: TextStyle(color: colors.textPrimary),
                          decoration: AppFormStyles.inputDecoration(
                            context,
                            label: 'Category Name *',
                            icon: Icons.label_outline,
                          ),
                          validator: (val) => (val == null || val.trim().isEmpty)
                              ? 'Name is required'
                              : null,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _nameArController,
                          style: TextStyle(color: colors.textPrimary),
                          decoration: AppFormStyles.inputDecoration(
                            context,
                            label: 'Name (Arabic)',
                            icon: Icons.translate,
                          ),
                          textDirection: TextDirection.rtl,
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: TextFormField(
                                controller: _imageUrlController,
                                style: TextStyle(color: colors.textPrimary),
                                decoration: AppFormStyles.inputDecoration(
                                  context,
                                  label: 'Image URL',
                                  icon: Icons.image_outlined,
                                ),
                                validator: (val) {
                                  if (val == null || val.trim().isEmpty) return null;
                                  final uri = Uri.tryParse(val.trim());
                                  if (uri == null || !uri.scheme.startsWith('http')) {
                                    return 'Enter a valid http/https URL';
                                  }
                                  return null;
                                },
                                onChanged: _handleCategoryImageUrlChanged,
                              ),
                            ),
                            const SizedBox(width: 12),
                            ElevatedButton.icon(
                              onPressed: (_isLoading || _isUploadingImage)
                                  ? null
                                  : _uploadCategoryImage,
                              icon: _isUploadingImage
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.cloud_upload, size: 18),
                              label: Text(
                                  _isUploadingImage ? 'Uploading...' : 'Upload'),
                              style: AppFormStyles.primaryButton(context),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _sortOrderController,
                          style: TextStyle(color: colors.textPrimary),
                          decoration: AppFormStyles.inputDecoration(
                            context,
                            label: 'Sort Order',
                            helperText: 'Lower numbers appear first',
                            icon: Icons.sort,
                          ),
                          keyboardType: TextInputType.number,
                          validator: (val) {
                            if (val == null || val.trim().isEmpty) return null;
                            final numVal = int.tryParse(val.trim());
                            if (numVal == null) return 'Must be a valid number';
                            if (numVal < 0) return 'Cannot be negative';
                            return null;
                          },
                        ),
                        const SizedBox(height: 12),
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'Active Category',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: Text(
                            _isActive
                                ? 'Visible for menu ordering'
                                : 'Hidden from menu ordering',
                            style: TextStyle(color: colors.textSecondary),
                          ),
                          value: _isActive,
                          activeColor: colors.primary,
                          onChanged: _isLoading
                              ? null
                              : (value) => setState(() => _isActive = value),
                        ),
                        if (isSuperAdmin) ...[
                          const SizedBox(height: 16),
                          MultiBranchSelector(
                            selectedIds: _selectedBranchIds,
                            shrinkWrap: true,
                            onChanged: (selected) =>
                                setState(() => _selectedBranchIds = selected),
                          ),
                        ] else ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colors.primary.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                  color: colors.primary.withValues(alpha: 0.2)),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.business_outlined,
                                    size: 16, color: colors.primary),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Assigned Branch: ${context.watch<BranchFilterService>().getBranchName(_firstScopedBranch(userScope) ?? '')}',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: colors.textPrimary,
                                        fontWeight: FontWeight.w500),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (_isEdit) ...[
                          const SizedBox(height: 16),
                          _buildActiveOffersCard(context),
                        ],
                        const SizedBox(height: 16),
                      ],
                    ),
                  ),
                ),
              ),
              Divider(height: 1, color: colors.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed:
                            _isLoading ? null : () => Navigator.pop(context),
                        style: AppFormStyles.outlineButton(context),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: _isLoading ? null : _saveCategory,
                        style: AppFormStyles.primaryButton(context),
                        child: _isLoading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Text(_isEdit ? 'Update' : 'Add'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveOffersCard(BuildContext context) {
    if (!_isEdit || widget.doc == null) return const SizedBox.shrink();

    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final userScope = context.watch<UserScopeService>();
    final filterService = context.watch<BranchFilterService>();
    final currentBranch = filterService.selectedBranchId ??
        (userScope.branchIds.isNotEmpty ? userScope.branchIds.first : '');
    final effectiveBranchIds =
        filterService.getFilterBranchIds(userScope.branchIds);
    final isSuperAdminScope =
        (userScope.isSuperAdmin || userScope.isDevAdmin) &&
            effectiveBranchIds.isEmpty;

    return StreamBuilder<QuerySnapshot>(
      stream: BranchQuerySnapshotHelper.streamByBranches(
        baseQuery: FirebaseFirestore.instance.collection('promoSales'),
        branchIds: effectiveBranchIds,
        isSuperAdmin: isSuperAdminScope,
        filter: (doc) => doc.data()['isActive'] == true,
        operation: 'MenuManagementWidgets.activePromoSales',
      ),
      builder: (context, salesSnapshot) {
        if (salesSnapshot.connectionState == ConnectionState.waiting) {
          return Container(
            height: 50,
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: colors.primary),
                ),
                const SizedBox(width: 8),
                Text('Loading active offers...',
                    style: TextStyle(
                        color: colors.textSecondary, fontSize: 12)),
              ],
            ),
          );
        }

        final now = TimeUtils.nowQatar();
        final activeSales = <Map<String, dynamic>>[];

        if (salesSnapshot.hasData) {
          for (var doc in salesSnapshot.data!.docs) {
            final data = doc.data() as Map<String, dynamic>;
            final startDate = (data['startDate'] as Timestamp?)?.toDate();
            final endDate = (data['endDate'] as Timestamp?)?.toDate();

            // 1. Time range check
            if (startDate != null && now.isBefore(startDate)) continue;
            if (endDate != null && now.isAfter(endDate)) continue;

            // 2. Branch overlap check
            final promoBranchIds = List<String>.from(
                data['branchIds'] ?? data['branchids'] ?? []);
            final categoryBranchIds = _selectedBranchIds;

            bool branchMatch = false;
            if (currentBranch.isNotEmpty) {
              if (promoBranchIds.isEmpty ||
                  promoBranchIds.contains(currentBranch)) {
                branchMatch = true;
              }
            } else {
              if (promoBranchIds.isEmpty || categoryBranchIds.isEmpty) {
                branchMatch = true;
              } else {
                branchMatch = promoBranchIds
                    .any((bid) => categoryBranchIds.contains(bid));
              }
            }
            if (!branchMatch) continue;

            // 3. Target scope check: applies to category or all
            final targetType = data['targetType']?.toString() ?? 'all';
            bool targetMatch = false;
            if (targetType == 'all') {
              targetMatch = true;
            } else if (targetType == 'category') {
              final targetCategoryIds =
                  List<String>.from(data['targetCategoryIds'] ?? []);
              if (targetCategoryIds.contains(widget.doc!.id)) {
                targetMatch = true;
              }
            }
            if (!targetMatch) continue;

            activeSales.add({
              'id': doc.id,
              'name': data['name'] ?? 'Campaign',
              'discountType': data['discountType'] ?? 'percentage',
              'discountValue':
                  (data['discountValue'] as num?)?.toDouble() ?? 0.0,
              'endDate': endDate,
            });
          }
        }

        if (activeSales.isEmpty) {
          return const SizedBox.shrink();
        }

        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: isDark
                  ? [
                      const Color(0xFF4527A0).withOpacity(0.25),
                      const Color(0xFF673AB7).withOpacity(0.15),
                    ]
                  : [
                      const Color(0xFFF3E5F5),
                      const Color(0xFFEDE7F6),
                    ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isDark
                  ? const Color(0xFF673AB7).withOpacity(0.4)
                  : const Color(0xFFD1C4E9),
              width: 1.5,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.campaign_rounded,
                    color: isDark
                        ? const Color(0xFFB39DDB)
                        : const Color(0xFF5E35B1),
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'Active Category Offers',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: isDark
                          ? const Color(0xFFEDE7F6)
                          : const Color(0xFF4527A0),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ...activeSales.map((sale) {
                final discountVal = sale['discountValue'];
                final isPercentage = sale['discountType'] == 'percentage';
                final discountStr = isPercentage
                    ? '${discountVal.toStringAsFixed(0)}% OFF'
                    : 'QAR ${discountVal.toStringAsFixed(2)} OFF';
                final endDate = sale['endDate'] as DateTime?;
                final expiryText = endDate != null
                    ? 'Ends ${intl.DateFormat('MMM dd').format(endDate)}'
                    : 'Ongoing';

                return Padding(
                  padding: const EdgeInsets.only(bottom: 6.0),
                  child: Row(
                    children: [
                      Icon(
                        Icons.circle,
                        size: 6,
                        color: isDark ? Colors.amber.shade300 : Colors.amber.shade700,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: RichText(
                          text: TextSpan(
                            style: TextStyle(
                              fontSize: 12.5,
                              color: colors.textPrimary,
                            ),
                            children: [
                              TextSpan(
                                text: '${sale['name']}: ',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                              TextSpan(
                                text: discountStr,
                                style: TextStyle(
                                  color: isDark
                                      ? const Color(0xFFB2FF59)
                                      : const Color(0xFF2E7D32),
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              TextSpan(
                                text: ' ($expiryText)',
                                style: TextStyle(
                                  color: colors.textSecondary,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        );
      },
    );
  }
}

// Minimal placeholder for MenuItemDialog and MenuItemCard - fully implementation would be copied similarly
// I will populate them fully in the next steps if needed, but for now I provided the Category ones as a start pattern.
// Wait, I should provide full implementation to be useful.

class MenuItemCard extends StatelessWidget {
  final QueryDocumentSnapshot item;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const MenuItemCard({
    super.key,
    required this.item,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final data = item.data() as Map<String, dynamic>;
    final isAvailable = data['isAvailable'] ?? false;
    final isPopular = data['isPopular'] ?? false;
    final imageUrl = data['imageUrl'] as String?;
    final name = data['name'] ?? 'Unnamed Item';
    final nameAr = data['name_ar'] as String? ?? '';
    final description = data['description'] ?? 'No description';
    final descriptionAr = data['description_ar'] as String? ?? '';
    final price = (data['price'] as num?)?.toDouble() ?? 0.0;
    final discountedPrice = (data['discountedPrice'] as num?)?.toDouble();
    final discountExpiryTimestamp = data['discountExpiryDate'] as Timestamp?;
    final discountExpiryDate = discountExpiryTimestamp?.toDate();

    // Smart Reversion Logic: Check if discount is still valid
    final bool isDiscountValid = discountedPrice != null &&
        discountedPrice > 0 &&
        (discountExpiryDate == null ||
            DateTime.now().isBefore(discountExpiryDate));

    final bool hasDiscount = isDiscountValid;
    final variants = data['variants'] as Map? ?? {};
    final tags = data['tags'] as Map? ?? {};

    final userScope = context.read<UserScopeService>();
    final branchFilter = context.watch<BranchFilterService>();
    final selectedBranchId = branchFilter.selectedBranchId;
    final menuInventoryIntegrationEnabled = FeatureAccessMatrix
        .menuInventoryIntegration
        .allowsOperational(context.watch<AppFeatureService>());

    // ── Tier-aware OOS resolution ─────────────────────────────────────────
    // OutOfStockResolver is the single source of truth. Basic / Intermediate
    // tiers suppress ingredient-based OOS even if stale computed fields exist.
    final oosReason = OutOfStockResolver.resolve(
      data,
      selectedBranchId: selectedBranchId,
      fallbackBranchIds: userScope.branchIds,
      ingredientTrackingEnabled: menuInventoryIntegrationEnabled,
    );
    final isOutOfStock = oosReason != OutOfStockReason.none;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A2E),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF2E2E5A)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => _showMenuItemDetails(context),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      color: Colors.amber.withOpacity(0.1),
                    ),
                    child: imageUrl != null && imageUrl.isNotEmpty
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: Image.network(
                              imageUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) =>
                                  Icon(
                                Icons.fastfood_rounded,
                                color: Colors.amber.shade600,
                                size: 40,
                              ),
                            ),
                          )
                        : Icon(
                            Icons.fastfood_rounded,
                            color: Colors.amber.shade600,
                            size: 40,
                          ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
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
                                    name,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 18,
                                      color: Colors.white,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (nameAr.isNotEmpty)
                                    Text(
                                      nameAr,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w500,
                                        fontSize: 16,
                                        color: Color(0xFF94A3B8),
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textDirection: TextDirection.rtl,
                                    ),
                                ],
                              ),
                            ),
                            if (isPopular)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.amber.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.star_rounded,
                                      size: 14,
                                      color: Colors.amber.shade600,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'POPULAR',
                                      style: TextStyle(
                                        color: Colors.amber.shade700,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          description,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xFF94A3B8),
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (descriptionAr.isNotEmpty)
                          Text(
                            descriptionAr,
                            style: const TextStyle(
                              fontSize: 13,
                              color: Color(0xFF94A3B8),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textDirection: TextDirection.rtl,
                          ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Text(
                              CurrencyFormatter.format(
                                  (hasDiscount ? discountedPrice : price)),
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: hasDiscount
                                    ? Colors.green
                                    : const Color(0xFF8AB4F8),
                              ),
                            ),
                            if (hasDiscount) ...[
                              const SizedBox(width: 8),
                              Text(
                                CurrencyFormatter.format(price),
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey,
                                  decoration: TextDecoration.lineThrough,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (variants.isNotEmpty || tags.isNotEmpty || isOutOfStock)
                Wrap(
                  spacing: 8.0,
                  runSpacing: 8.0,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  alignment: WrapAlignment.start,
                  children: [
                    // Combined list for display
                    ...[
                      if (variants.isNotEmpty)
                        {
                          'label':
                              '${variants.length} ${variants.length > 1 ? "Variants" : "Variant"}',
                          'type': 'variant'
                        },
                      ...tags.entries
                          .where((e) => e.value == true)
                          .map((e) => {'label': e.key, 'type': 'tag'}),
                    ].take(3).map((item) {
                      final isVariant = item['type'] == 'variant';
                      return Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: isVariant
                              ? Colors.blue.withOpacity(0.1)
                              : const Color(0xFF8AB4F8).withOpacity(0.1),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: isVariant
                                  ? Colors.blue.withOpacity(0.2)
                                  : const Color(0xFF8AB4F8).withOpacity(0.2)),
                        ),
                        child: Text(
                          item['label'] as String,
                          style: TextStyle(
                            color: isVariant
                                ? Colors.blue.shade700
                                : Colors.deepPurple.shade700,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      );
                    }),
                    // Remaining count indicator
                    if ((variants.isNotEmpty ? 1 : 0) +
                            tags.entries.where((e) => e.value == true).length >
                        3)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.grey.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(16),
                          border:
                              Border.all(color: Colors.grey.withOpacity(0.2)),
                        ),
                        child: Text(
                          '+${((variants.isNotEmpty ? 1 : 0) + tags.entries.where((e) => e.value == true).length) - 3}',
                          style: TextStyle(
                            color: Colors.grey.shade700,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    if (isOutOfStock)
                      _OosChip(reason: oosReason),
                  ],
                ),
              const SizedBox(height: 16),
              SizedBox(
                height: 48,
                child: Row(
                  children: [
                    // Invisible dummy switch for balancing centering
                    IgnorePointer(
                      child: Opacity(
                        opacity: 0.0,
                        child: Transform.scale(
                          scale: 0.8,
                          child: Switch(
                            value: isAvailable,
                            onChanged:
                                (v) {}, // Dummy callback for size matching
                            activeColor: Colors.transparent,
                            inactiveThumbColor: Colors.transparent,
                            inactiveTrackColor: Colors.transparent,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: isAvailable
                                ? Colors.green.withOpacity(0.1)
                                : Colors.red.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isAvailable
                                  ? Colors.green.withOpacity(0.3)
                                  : Colors.red.withOpacity(0.3),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isAvailable
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_off,
                                size: 16,
                                color: isAvailable ? Colors.green : Colors.red,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                isAvailable ? 'AVAILABLE' : 'UNAVAILABLE',
                                style: TextStyle(
                                  color:
                                      isAvailable ? Colors.green : Colors.red,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Transform.scale(
                      scale: 0.8,
                      child: Switch(
                        value: isAvailable,
                        onChanged: (value) async {
                          await item.reference.update({'isAvailable': value});
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Item ${value ? 'activated' : 'deactivated'}!',
                                ),
                                backgroundColor: Colors.green,
                              ),
                            );
                          }
                        },
                        activeColor: Colors.green,
                        inactiveThumbColor: Colors.red,
                        inactiveTrackColor: Colors.red.withOpacity(0.5),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.visibility_outlined, size: 18),
                    label: const Text('View'),
                    onPressed: () => _showMenuItemDetails(context),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF8AB4F8),
                      side: BorderSide(
                          color: const Color(0xFF8AB4F8).withOpacity(0.5)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 16),
                    ),
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                    onPressed: onEdit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF8AB4F8),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(
                          vertical: 12, horizontal: 16),
                    ),
                  ),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.red.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: IconButton(
                      icon: const Icon(Icons.delete_outline_rounded,
                          color: Colors.red),
                      onPressed: onDelete,
                      tooltip: 'Delete Menu Item',
                      padding: const EdgeInsets.all(12),
                      constraints: const BoxConstraints(),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showMenuItemDetails(BuildContext context) {
    final data = item.data() as Map<String, dynamic>;
    final imageUrl = data['imageUrl'] as String?;
    final variants = (data['variants'] as Map?)?.map(
            (k, v) => MapEntry(k.toString(), v as Map<String, dynamic>)) ??
        {};
    final tags = (data['tags'] as Map?)
            ?.map((k, v) => MapEntry(k.toString(), v as bool)) ??
        {};
    final estimatedTime = data['EstimatedTime'] as String?;
    final branchIds = data['branchIds'];
    final branchIdsText =
        branchIds != null && branchIds is List && branchIds.isNotEmpty
            ? branchIds.map((id) => id.toString()).join(', ')
            : 'Not assigned';

    final userScope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();
    final selectedBranchId = branchFilter.selectedBranchId;
    final menuInventoryIntegrationEnabled = FeatureAccessMatrix
        .menuInventoryIntegration
        .allowsOperational(context.read<AppFeatureService>());

    // ── Tier-aware OOS resolution ─────────────────────────────────────────
    final isOutOfStock = OutOfStockResolver.isOutOfStock(
      data,
      selectedBranchId: selectedBranchId,
      fallbackBranchIds: userScope.branchIds,
      ingredientTrackingEnabled: menuInventoryIntegrationEnabled,
    );

    showDialog(
      context: context,
      builder: (dialogContext) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.transparent,
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.85,
            maxWidth: MediaQuery.of(context).size.width * 0.9,
          ),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.1),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 140,
                decoration: BoxDecoration(
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                  gradient: LinearGradient(
                    colors: [
                      Colors.amber.shade400,
                      Colors.amber.shade600,
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Stack(
                  children: [
                    if (imageUrl?.isNotEmpty == true)
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(20)),
                          child: Image.network(
                            imageUrl!,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) =>
                                _buildDefaultMenuHeader(),
                          ),
                        ),
                      )
                    else
                      _buildDefaultMenuHeader(),
                    if (data['isPopular'] == true)
                      Positioned(
                        top: 16,
                        left: 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.amber,
                            borderRadius: BorderRadius.circular(20),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.amber.withOpacity(0.3),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              Icon(Icons.star, color: Colors.white, size: 14),
                              SizedBox(width: 4),
                              Text(
                                'POPULAR',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (isOutOfStock)
                      Positioned(
                        top: 16,
                        left: data['isPopular'] == true ? 100 : 16,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.orange,
                            borderRadius: BorderRadius.circular(20),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.orange.withOpacity(0.3),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: const [
                              Icon(Icons.inventory_2,
                                  color: Colors.white, size: 14),
                              SizedBox(width: 4),
                              Text(
                                'OUT OF STOCK',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Colors.black.withOpacity(0.7),
                              Colors.transparent,
                            ],
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                          ),
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(20)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    data['name'] ?? 'Menu Item Details',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 22,
                                      fontWeight: FontWeight.bold,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (data['name_ar'] != null &&
                                      data['name_ar'].isNotEmpty)
                                    Text(
                                      data['name_ar'],
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 20,
                                        fontWeight: FontWeight.w500,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      textDirection: TextDirection.rtl,
                                    ),
                                  const SizedBox(height: 4),
                                  Text(
                                    CurrencyFormatter.format(
                                        (data['price'] as num? ?? 0.0)
                                            .toDouble()),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 18,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.3),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: IconButton(
                          icon: const Icon(Icons.close_rounded,
                              color: Colors.white),
                          onPressed: () => Navigator.of(dialogContext).pop(),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: (data['isAvailable'] == true
                                      ? Colors.green
                                      : Colors.red)
                                  .withOpacity(0.1),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: (data['isAvailable'] == true
                                        ? Colors.green
                                        : Colors.red)
                                    .withOpacity(0.3),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  data['isAvailable'] == true
                                      ? Icons.check_circle
                                      : Icons.cancel,
                                  color: data['isAvailable'] == true
                                      ? Colors.green
                                      : Colors.red,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  data['isAvailable'] == true
                                      ? 'AVAILABLE'
                                      : 'UNAVAILABLE',
                                  style: TextStyle(
                                    color: data['isAvailable'] == true
                                        ? Colors.green
                                        : Colors.red,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          Text(
                            'ID: ${item.id}',
                            style: TextStyle(
                              color: Colors.grey[600],
                              fontSize: 12,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      if (data['description']?.isNotEmpty == true) ...[
                        Text(
                          data['description'],
                          style: TextStyle(
                            fontSize: 15,
                            color: Colors.grey[700],
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 24),
                      ],
                      _buildEnhancedMenuDetailSection(
                        'Basic Information',
                        Icons.info_outline,
                        [
                          if (estimatedTime?.isNotEmpty == true)
                            _buildEnhancedMenuDetailRow(
                              Icons.timer_outlined,
                              'Estimated Time',
                              '$estimatedTime mins',
                              color: Colors.orange,
                            ),
                          _buildEnhancedMenuDetailRow(
                            Icons.category_outlined,
                            'Category ID',
                            data['categoryId'] ?? 'Uncategorized',
                            color: Colors.blue,
                          ),
                          _buildEnhancedMenuDetailRow(
                            Icons.business_outlined,
                            'Branch IDs',
                            branchIdsText,
                            color: (branchIds != null &&
                                    branchIds is List &&
                                    branchIds.isNotEmpty)
                                ? Colors.blue
                                : Colors.grey,
                          ),
                          _buildEnhancedMenuDetailRow(
                            Icons.inventory_2,
                            'Stock Status',
                            isOutOfStock ? 'Out of Stock' : 'In Stock',
                            color: isOutOfStock ? Colors.orange : Colors.green,
                          ),
                        ],
                      ),
                      if (variants.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _buildEnhancedMenuDetailSection(
                          'Variants',
                          Icons.tune_outlined,
                          [
                            ...variants.entries.map((variant) {
                              final variantName =
                                  variant.value['name'] as String? ??
                                      'Unnamed Variant';
                              final variantPrice =
                                  (variant.value['variantprice'] as num? ?? 0.0)
                                      .toStringAsFixed(2);
                              return Container(
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.blue.withOpacity(0.05),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: Colors.blue.withOpacity(0.2)),
                                ),
                                child: Row(
                                  children: [
                                    Icon(Icons.label_outline,
                                        size: 16, color: Colors.blue.shade600),
                                    const SizedBox(width: 8),
                                    Expanded(
                                        child: Text(variantName,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w500))),
                                    Text(
                                      '+QAR $variantPrice',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: Colors.blue.shade700,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        ),
                      ],
                      if (tags.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _buildEnhancedMenuDetailSection(
                          'Tags',
                          Icons.local_offer_outlined,
                          [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: tags.entries.map((entry) {
                                final isActive = entry.value == true;
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: isActive
                                        ? const Color(0xFF8AB4F8)
                                            .withOpacity(0.1)
                                        : Colors.grey[200],
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: isActive
                                          ? const Color(0xFF8AB4F8)
                                              .withOpacity(0.3)
                                          : Colors.grey.withOpacity(0.3),
                                    ),
                                  ),
                                  child: Text(
                                    entry.key,
                                    style: TextStyle(
                                      color: isActive
                                          ? Colors.deepPurple.shade700
                                          : Colors.grey[600],
                                      fontSize: 12,
                                      fontWeight: isActive
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 24),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () {
                                Navigator.of(dialogContext).pop();
                                onEdit();
                              },
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              label: const Text('Edit Item'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFF8AB4F8),
                                side: BorderSide(
                                    color: const Color(0xFF8AB4F8)
                                        .withOpacity(0.5)),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: () {
                                Navigator.of(dialogContext).pop();
                                onDelete();
                              },
                              icon: const Icon(Icons.delete_outline, size: 18),
                              label: const Text('Delete'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.red,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDefaultMenuHeader() {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            Colors.amber.shade400,
            Colors.amber.shade600,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: const Center(
        child: Icon(
          Icons.fastfood_rounded,
          color: Colors.white,
          size: 48,
        ),
      ),
    );
  }

  Widget _buildEnhancedMenuDetailSection(
      String title, IconData icon, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: const Color(0xFF8AB4F8).withOpacity(0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                icon,
                color: const Color(0xFF8AB4F8),
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              title,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Color(0xFF8AB4F8),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.grey[50],
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.grey[200]!),
          ),
          child: Column(
            children: children,
          ),
        ),
      ],
    );
  }

  Widget _buildEnhancedMenuDetailRow(IconData icon, String label, String value,
      {Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color ?? Colors.deepPurple.shade400),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: Text(
              '$label:',
              style: const TextStyle(
                fontWeight: FontWeight.w500,
                fontSize: 14,
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 14,
                color: color ?? Colors.black87,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class CategoryDropdown extends StatelessWidget {
  final String? selectedId;
  final UserScopeService userScope;
  final ValueChanged<String?> onChanged;

  const CategoryDropdown({
    super.key,
    required this.selectedId,
    required this.userScope,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final query = FirebaseFirestore.instance.collection('menu_categories');
    final stream = BranchQuerySnapshotHelper.streamByBranches(
      baseQuery: query,
      branchIds: userScope.branchIds,
      isSuperAdmin: userScope.isSuperAdmin || userScope.isDevAdmin,
      operation: 'Menu category dropdown widget',
    );

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: stream,
      builder: (context, snapshot) {
        if (!snapshot.hasData) return const LinearProgressIndicator();

        final items = SafeDropdown.uniqueItems(snapshot.data!.docs.map((doc) {
          final data = doc.data();
          final name = (data['name'] ?? '...').toString();
          final nameAr = (data['name_ar'] ?? data['nameAr'] ?? '').toString().trim();
          return DropdownMenuItem<String>(
            value: doc.id,
            child: Text(nameAr.isNotEmpty ? '$name ($nameAr)' : name),
          );
        }));
        final dropdownItems = [
          const DropdownMenuItem<String>(
              value: null, child: Text('Select Category')),
          ...items,
        ];

        return DropdownButtonFormField<String>(
          value: SafeDropdown.value(selectedId, dropdownItems),
          items: dropdownItems,
          dropdownColor: context.appColors.surface,
          onChanged: onChanged,
          decoration: InputDecoration(
            labelText: 'Category',
            border: OutlineInputBorder(),
            filled: true,
            fillColor: context.appColors.surfaceSubtle,
          ),
        );
      },
    );
  }
}

class MenuItemDialog extends StatefulWidget {
  final DocumentSnapshot? doc;
  const MenuItemDialog({super.key, this.doc});

  @override
  State<MenuItemDialog> createState() => _MenuItemDialogState();
}

class _MenuItemDialogState extends State<MenuItemDialog> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _nameController;
  late TextEditingController _nameArController;
  late TextEditingController _descController;
  late TextEditingController _descArController;
  late TextEditingController _priceController;
  late TextEditingController _imageUrlController;
  late TextEditingController _estimatedTimeController;
  late TextEditingController _sortOrderController;
  late TextEditingController _discountedPriceController;
  late TextEditingController _caloriesController;
  late bool _isAvailable;
  late bool _isPopular;
  late bool _isOutOfStock;
  bool _isAutoOutOfStock = false;
  String? _autoOutOfStockReason;
  bool _menuInventoryIntegrationEnabled = false;
  late bool _isHealthy;
  late bool _isSpicy;
  late bool _isVeg;
  int _preparationTime = 15;
  String? _selectedCategoryId;
  late List<String> _selectedBranchIds;
  DateTime? _discountExpiryDate;
  bool _isLoading = false;
  bool _isGlobal = false; // ✅ Apply to All Branches
  final ImageUploadService _imageUploadService = ImageUploadService();
  UploadedImageResult? _uploadedImageResult;

  bool get _effectiveAutoOutOfStock =>
      _menuInventoryIntegrationEnabled && _isAutoOutOfStock;
  bool get _effectiveOutOfStock => _isOutOfStock || _effectiveAutoOutOfStock;

  // Preparation time options in 5-minute intervals
  static const List<int> _prepTimeOptions = [
    5,
    10,
    15,
    20,
    25,
    30,
    35,
    40,
    45,
    50,
    55,
    60
  ];

  final List<Map<String, dynamic>> _variants = [];
  final Map<String, TextEditingController> _variantNameControllers = {};
  final Map<String, TextEditingController> _variantPriceControllers = {};
  final Map<String, bool> _tags = {
    'Vegan': false,
    'Gluten-Free': false,
    'Vegetarian': false,
    'Spicy': false,
    'Healthy': false,
  };

  bool get _isEdit => widget.doc != null;

  String _getStringFromDynamic(dynamic value, [String defaultValue = '']) {
    if (value == null) return defaultValue;
    if (value is String) return value;
    if (value is num) return value.toString();
    return defaultValue;
  }

  @override
  void initState() {
    super.initState();
    final data = widget.doc?.data() as Map<String, dynamic>? ?? {};

    _nameController = TextEditingController(text: data['name'] ?? '');
    _nameArController = TextEditingController(
        text: (data['name_ar'] ?? data['nameAr'] ?? '').toString());
    _descController = TextEditingController(text: data['description'] ?? '');
    _descArController = TextEditingController(
        text: (data['description_ar'] ?? data['descriptionAr'] ?? '')
            .toString());
    _priceController =
        TextEditingController(text: (data['price'] as num?)?.toString() ?? '');
    _imageUrlController = TextEditingController(text: data['imageUrl'] ?? '');
    _discountedPriceController = TextEditingController(
        text: (data['discountedPrice'] as num?)?.toString() ?? '');
    _estimatedTimeController = TextEditingController(
        text: _getStringFromDynamic(data['EstimatedTime'], '25-35'));
    _sortOrderController = TextEditingController(
        text: _getStringFromDynamic(data['sortOrder'], '0'));

    final expiryTimestamp = data['discountExpiryDate'] as Timestamp?;
    _discountExpiryDate = expiryTimestamp?.toDate();

    _isAvailable = data['isAvailable'] ?? true;
    _isPopular = data['isPopular'] ?? false;
    _isHealthy = data['tags']?['Healthy'] ?? false;
    _isSpicy = data['tags']?['Spicy'] ?? false;
    _isVeg = data['isVeg'] ?? false;
    _preparationTime = (data['preparationTime'] as num?)?.toInt() ?? 15;
    _caloriesController = TextEditingController(
        text: (data['calories'] as num?)?.toString() ?? '');
    final userScope = context.read<UserScopeService>();
    _selectedCategoryId = data['categoryId'];
    _selectedBranchIds = List<String>.from(data['branchIds'] ?? []);
    if (widget.doc == null && !userScope.isSuperAdmin) {
      _selectedBranchIds = List<String>.from(userScope.branchIds);
    }
    _isGlobal = data['isGlobal'] as bool? ?? false;

    final variantsData = data['variants'] as Map<String, dynamic>? ?? {};
    _variants.addAll(variantsData.entries.map((entry) {
      final val = entry.value is Map
          ? Map<String, dynamic>.from(entry.value as Map)
          : <String, dynamic>{};
      return {
        'id': entry.key,
        'name': val['name'] ?? '',
        'variantprice': ((val['variantprice'] ?? val['price'] ?? val['amount'])
                    as num?)
                ?.toDouble() ??
            0.0,
        if (val['recipeId'] != null) 'recipeId': val['recipeId'],
        if (val['ingredientId'] != null) 'ingredientId': val['ingredientId'],
        if (val['ingredientQuantity'] != null)
          'ingredientQuantity': val['ingredientQuantity'],
        if (val['ingredientUnit'] != null)
          'ingredientUnit': val['ingredientUnit'],
        if (val['ingredients'] != null) 'ingredients': val['ingredients'],
      };
    }));

    final tagsData = data['tags'] as Map<String, dynamic>? ?? {};
    _tags.forEach((key, value) {
      _tags[key] = tagsData[key] ?? false;
    });

    _menuInventoryIntegrationEnabled = FeatureAccessMatrix
        .menuInventoryIntegration
        .allowsOperational(context.read<AppFeatureService>());
    _refreshAutoOutOfStockState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = FeatureAccessMatrix.menuInventoryIntegration
        .allowsOperational(Provider.of<AppFeatureService>(context));
    if (_menuInventoryIntegrationEnabled != enabled) {
      _menuInventoryIntegrationEnabled = enabled;
      _refreshAutoOutOfStockState();
    }
  }

  void _refreshAutoOutOfStockState() {
    final data = widget.doc?.data() as Map<String, dynamic>? ?? {};
    final userScope = context.read<UserScopeService>();
    final filterService = context.read<BranchFilterService>();
    final currentBranch = filterService.selectedBranchId ?? _firstScopedBranch(userScope);
    _isOutOfStock = currentBranch != null &&
        OutOfStockResolver.isManualOOS(data, currentBranch);
    // Ingredient OOS is gated by the feature flag via OutOfStockResolver:
    // when _menuInventoryIntegrationEnabled is false (Basic tier), this
    // always returns false regardless of stale Firestore computed fields.
    _isAutoOutOfStock = currentBranch != null &&
        OutOfStockResolver.isIngredientOOS(
          data,
          currentBranch,
          ingredientTrackingEnabled: _menuInventoryIntegrationEnabled,
        );
    _autoOutOfStockReason =
        _menuInventoryIntegrationEnabled && currentBranch != null
            ? MenuItemStockAssessmentService.computedUnavailableReasonForBranch(
                data,
                currentBranch,
              )
            : null;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _nameArController.dispose();
    _descController.dispose();
    _descArController.dispose();
    _priceController.dispose();
    _imageUrlController.dispose();
    _estimatedTimeController.dispose();
    _sortOrderController.dispose();
    _discountedPriceController.dispose();
    _caloriesController.dispose();
    for (final ctrl in _variantNameControllers.values) {
      ctrl.dispose();
    }
    _variantNameControllers.clear();
    for (final ctrl in _variantPriceControllers.values) {
      ctrl.dispose();
    }
    _variantPriceControllers.clear();
    super.dispose();
  }

  Future<void> _saveMenuItem() async {
    if (!_formKey.currentState!.validate()) return;
    if (!mounted) return;

    setState(() => _isLoading = true);

    final userScope = context.read<UserScopeService>();
    final db = FirebaseFirestore.instance;

    List<String> branchIdsToSave;
    if (_isGlobal) {
      // ✅ Global item — let MenuGlobalService handle branchId expansion;
      // for now save with current branch(es), flag isGlobal=true
      branchIdsToSave = userScope.isSuperAdmin
          ? (_selectedBranchIds.isNotEmpty
              ? _selectedBranchIds
              : userScope.branchIds)
          : userScope.branchIds;
    } else if (userScope.isSuperAdmin) {
      branchIdsToSave = _selectedBranchIds;
    } else {
      branchIdsToSave = _selectedBranchIds
          .where((id) => userScope.branchIds.contains(id))
          .toList();
      if (branchIdsToSave.isEmpty && userScope.branchIds.isNotEmpty) {
        branchIdsToSave = List<String>.from(userScope.branchIds);
      }
    }

    if (branchIdsToSave.isEmpty) {
      if (!mounted) return;
      _showError(userScope.isSuperAdmin
          ? 'Please select at least one branch'
          : 'No branch assigned. Please contact administrator.');
      setState(() => _isLoading = false);
      return;
    }

    final Map<String, Map<String, dynamic>> variantsMap = {};
    for (var variant in _variants) {
      if (variant['name'].toString().isNotEmpty) {
        variantsMap[variant['id']] = {
          'name': variant['name'],
          'variantprice': variant['variantprice'],
          if (variant['recipeId'] != null) 'recipeId': variant['recipeId'],
          if (variant['ingredientId'] != null)
            'ingredientId': variant['ingredientId'],
          if (variant['ingredientQuantity'] != null)
            'ingredientQuantity': variant['ingredientQuantity'],
          if (variant['ingredientUnit'] != null)
            'ingredientUnit': variant['ingredientUnit'],
          if (variant['ingredients'] != null)
            'ingredients': variant['ingredients'],
        };
      }
    }

    final double? discountedPrice =
        double.tryParse(_discountedPriceController.text);

    final data = {
      'name': _nameController.text.trim(),
      'name_ar': _nameArController.text.trim(),
      'nameAr': _nameArController.text.trim(),
      'description': _descController.text.trim(),
      'description_ar': _descArController.text.trim(),
      'descriptionAr': _descArController.text.trim(),
      'price': double.tryParse(_priceController.text) ?? 0.0,
      'discountedPrice': (discountedPrice != null && discountedPrice > 0)
          ? discountedPrice
          : null,
      'imageUrl': _imageUrlController.text.trim(),
      'EstimatedTime': _estimatedTimeController.text.trim(),
      'sortOrder': int.tryParse(_sortOrderController.text) ?? 0,
      'isAvailable': _isAvailable,
      'isPopular': _isPopular,
      'isVeg': _isVeg,
      'calories': int.tryParse(_caloriesController.text.trim()),
      'preparationTime': _preparationTime,
      'categoryId': _selectedCategoryId,
      'branchIds': branchIdsToSave,
      'isGlobal': _isGlobal, // ✅ persist isGlobal flag
      'tags': _tags,
      'variants': variantsMap.isNotEmpty ? variantsMap : null,
      'discountExpiryDate': _discountExpiryDate != null
          ? Timestamp.fromDate(_discountExpiryDate!)
          : null,
      'lastUpdated': FieldValue.serverTimestamp(),
    };
    _applyMenuImageFields(data);

    try {
      if (_isEdit) {
        final filterService = context.read<BranchFilterService>();
        final currentBranch = filterService.selectedBranchId;
        final oosBranchIds = (currentBranch != null && currentBranch.isNotEmpty)
            ? [currentBranch]
            : branchIdsToSave;

        if (oosBranchIds.isNotEmpty) {
          data.addAll(MenuItemStockAssessmentService.manualOutOfStockUpdate(
            branchIds: oosBranchIds,
            isOutOfStock: _isOutOfStock,
            updatedBy: userScope.userIdentifier,
          ));
        }

        await db.collection('menu_items').doc(widget.doc!.id).update(data);
        _showSuccess('Menu item updated successfully!');
      } else {
        data.addAll(MenuItemStockAssessmentService.manualOutOfStockCreateFields(
          branchIds: branchIdsToSave,
          isOutOfStock: _isOutOfStock,
          updatedBy: userScope.userIdentifier,
        ));

        await db.collection('menu_items').add(data);
        _showSuccess('Menu item added successfully!');
      }
      await _deletePreviousMenuImageIfReplaced();

      // Auto-link the category to the selected branches
      if (_selectedCategoryId != null && branchIdsToSave.isNotEmpty) {
        try {
          await db
              .collection('menu_categories')
              .doc(_selectedCategoryId)
              .update({
            'branchIds': FieldValue.arrayUnion(branchIdsToSave),
          });
        } catch (e) {
          debugPrint('Could not auto-link category: $e');
        }
      }

      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      _showError('Error saving menu item: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: Colors.green,
        content: Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.white, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
  }

  Future<void> _uploadMenuImage() async {
    final result = await _imageUploadService.pickCompressAndUploadImage(
      context: context,
      storageFolder: 'menu_items',
      filePrefix: _isEdit ? widget.doc!.id : _nameController.text.trim(),
      quality: 82,
      maxWidth: 1400,
      maxHeight: 1400,
      maxFileSizeBytes: 1200 * 1024,
    );
    if (result == null || !mounted) return;
    setState(() {
      _uploadedImageResult = result;
      _imageUrlController.text = result.downloadUrl;
    });
    _showSuccess('Image compressed and uploaded successfully!');
  }

  void _handleMenuImageUrlChanged(String value) {
    if (_uploadedImageResult != null &&
        value.trim() != _uploadedImageResult!.downloadUrl) {
      _uploadedImageResult = null;
    }
    setState(() {});
  }

  void _applyMenuImageFields(Map<String, dynamic> data) {
    final imageUrl = _imageUrlController.text.trim();
    if (_uploadedImageResult != null &&
        imageUrl == _uploadedImageResult!.downloadUrl) {
      data.addAll({
        'imageUrl': _uploadedImageResult!.downloadUrl,
        'imageStoragePath': _uploadedImageResult!.storagePath,
        'imageContentType': _uploadedImageResult!.contentType,
        'imageSizeBytes': _uploadedImageResult!.sizeBytes,
        'imageOriginalSizeBytes': _uploadedImageResult!.originalSizeBytes,
        'imageOriginalName': _uploadedImageResult!.originalName,
        'imageCompressed': _uploadedImageResult!.compressed,
        'imageMetadata': _uploadedImageResult!.toFirestore(),
        'imageUpdatedAt': FieldValue.serverTimestamp(),
      });
      return;
    }

    final originalData = widget.doc?.data() as Map<String, dynamic>? ?? {};
    final originalImageUrl = (originalData['imageUrl'] ?? '').toString();
    if (imageUrl.isEmpty || imageUrl != originalImageUrl) {
      data.addAll({
        'imageStoragePath': null,
        'imageContentType': null,
        'imageSizeBytes': null,
        'imageOriginalSizeBytes': null,
        'imageOriginalName': null,
        'imageCompressed': null,
        'imageMetadata': null,
        'imageUpdatedAt':
            imageUrl.isEmpty ? null : FieldValue.serverTimestamp(),
      });
    }
  }

  Future<void> _deletePreviousMenuImageIfReplaced() async {
    final uploaded = _uploadedImageResult;
    if (uploaded == null) return;
    final originalData = widget.doc?.data() as Map<String, dynamic>? ?? {};
    final oldPath = (originalData['imageStoragePath'] ?? '').toString().trim();
    if (oldPath.isEmpty ||
        oldPath == uploaded.storagePath ||
        !oldPath.startsWith('menu_items/')) {
      return;
    }
    await _imageUploadService.deleteImageByPath(oldPath);
  }

  void _showMultiSelect() async {
    final userScope = context.read<UserScopeService>();
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Select Branches'),
        content: SizedBox(
          width: double.maxFinite,
          child: MultiBranchSelector(
            selectedIds: _selectedBranchIds,
            allowedBranchIds: userScope.isSuperAdmin ? null : userScope.branchIds,
            onChanged: (selected) {
              if (!mounted) return;
              setState(() => _selectedBranchIds = selected);
              Navigator.of(context).pop();
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _addVariant() {
    if (!mounted) return;
    setState(() {
      _variants.add({
        'id': DateTime.now().millisecondsSinceEpoch.toString(),
        'name': '',
        'variantprice': 0.0,
      });
    });
  }


  void _removeVariant(int index) {
    if (!mounted) return;
    final vId = _variants[index]['id']?.toString() ?? '$index';
    _variantNameControllers[vId]?.dispose();
    _variantNameControllers.remove(vId);
    _variantPriceControllers[vId]?.dispose();
    _variantPriceControllers.remove(vId);
    setState(() {
      _variants.removeAt(index);
    });
  }

  Widget _buildVariantField(Map<String, dynamic> variant, int index) {
    final colors = context.appColors;
    final String vId = variant['id']?.toString() ?? '$index';
    if (!_variantNameControllers.containsKey(vId)) {
      _variantNameControllers[vId] =
          TextEditingController(text: variant['name'] ?? '');
    }
    final nameController = _variantNameControllers[vId]!;

    if (!_variantPriceControllers.containsKey(vId)) {
      _variantPriceControllers[vId] = TextEditingController(
          text: (variant['variantprice'] as num?)?.toStringAsFixed(2) ?? '0.00');
    }
    final priceController = _variantPriceControllers[vId]!;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                Icon(Icons.label_outline,
                    size: 20, color: colors.primary),
                const SizedBox(width: 8),
                Text(
                  'Variant ${index + 1}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: colors.primary,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.delete_outline,
                      size: 18, color: Colors.red),
                  onPressed: () => _removeVariant(index),
                  tooltip: 'Remove Variant',
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: nameController,
              decoration: InputDecoration(
                labelText: 'Variant Name *',
                border: OutlineInputBorder(),
                filled: true,
                fillColor: colors.surfaceSubtle,
              ),
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return 'Please enter a name';
                }
                return null;
              },
              onChanged: (value) {
                variant['name'] = value;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: priceController,
              decoration: InputDecoration(
                labelText: 'Additional Price *',
                border: OutlineInputBorder(),
                filled: true,
                fillColor: colors.surfaceSubtle,
                prefixText: AppConstants.currencySymbol,
              ),
              keyboardType: TextInputType.numberWithOptions(decimal: true),
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return 'Please enter a price';
                }
                if (double.tryParse(value) == null) {
                  return 'Please enter a valid number';
                }
                return null;
              },
              onChanged: (value) {
                variant['variantprice'] = double.tryParse(value) ?? 0.0;
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon) {
    final colors = context.appColors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: colors.primary,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToggleRow(
      String title, bool value, IconData icon, Function(bool) onChanged) {
    final colors = context.appColors;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      child: SwitchListTile.adaptive(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        title: Row(
          children: [
            Icon(icon,
                size: 20, color: value ? colors.primary : colors.textMuted),
            const SizedBox(width: 8),
            Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                color: value ? colors.primary : colors.textPrimary,
              ),
            ),
          ],
        ),
        value: value,
        onChanged: onChanged,
        activeColor: colors.primary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userScope = context.watch<UserScopeService>();
    final isSuperAdmin = userScope.isSuperAdmin;
    final colors = context.appColors;

    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.border),
      ),
      child: SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.all(24),
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    _isEdit ? 'Edit Menu Item' : 'Add Menu Item',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: colors.primary,
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close,
                        size: 20, color: colors.textSecondary),
                    onPressed: () => Navigator.of(context).pop(),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildSectionHeader(
                        'Basic Information', Icons.info_outline),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _nameController,
                      decoration: InputDecoration(
                        labelText: 'Item Name *',
                        border: OutlineInputBorder(),
                        filled: true,
                        fillColor: context.appColors.surfaceSubtle,
                      ),
                      validator: (val) =>
                          val!.isEmpty ? 'Name is required' : null,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _nameArController,
                      decoration: InputDecoration(
                        labelText: 'Item Name (Arabic)',
                        border: OutlineInputBorder(),
                        filled: true,
                        fillColor: context.appColors.surfaceSubtle,
                      ),
                      textDirection: TextDirection.rtl,
                      keyboardType: TextInputType.text,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _descController,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Description',
                        border: OutlineInputBorder(),
                        filled: true,
                        fillColor: context.appColors.surfaceSubtle,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _descArController,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Description (Arabic)',
                        border: OutlineInputBorder(),
                        filled: true,
                        fillColor: context.appColors.surfaceSubtle,
                      ),
                      textDirection: TextDirection.rtl,
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _priceController,
                            decoration: InputDecoration(
                              labelText: 'Price (QAR) *',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                              prefixText: AppConstants.currencySymbol,
                            ),
                            keyboardType:
                                TextInputType.numberWithOptions(decimal: true),
                            validator: (val) =>
                                val!.isEmpty ? 'Price is required' : null,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: _discountedPriceController,
                            decoration: InputDecoration(
                              labelText: 'Discounted Price',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                              prefixText: AppConstants.currencySymbol,
                              helperText: 'Optional',
                            ),
                            keyboardType:
                                TextInputType.numberWithOptions(decimal: true),
                            onChanged: (val) {
                              setState(
                                  () {}); // Trigger rebuild to show/hide expiry picker
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    // Discount Expiry Date Picker
                    if (_discountedPriceController.text.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.withOpacity(0.05),
                          borderRadius: BorderRadius.circular(12),
                          border:
                              Border.all(color: Colors.amber.withOpacity(0.3)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.event_note, color: Colors.amber),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Discount Expiry Date',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                  Text(
                                    _discountExpiryDate == null
                                        ? 'No expiry set (Always active)'
                                        : 'Expires on: ${intl.DateFormat('MMM dd, yyyy').format(_discountExpiryDate!)}',
                                    style: TextStyle(
                                      color: Colors.grey[700],
                                      fontSize: 13,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () async {
                                final picked = await showDatePicker(
                                  context: context,
                                  initialDate: _discountExpiryDate ??
                                      DateTime.now()
                                          .add(const Duration(days: 7)),
                                  firstDate: DateTime.now(),
                                  lastDate: DateTime.now()
                                      .add(const Duration(days: 365)),
                                );
                                if (picked != null) {
                                  setState(() => _discountExpiryDate = picked);
                                }
                              },
                              icon: const Icon(Icons.calendar_today, size: 16),
                              label: Text(_discountExpiryDate == null
                                  ? 'Set'
                                  : 'Change'),
                            ),
                            if (_discountExpiryDate != null)
                              IconButton(
                                icon: const Icon(Icons.clear,
                                    size: 16, color: Colors.red),
                                onPressed: () =>
                                    setState(() => _discountExpiryDate = null),
                              ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 12),
                    // Calories and Preparation Time in one row
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _caloriesController,
                            decoration: InputDecoration(
                              labelText: 'Calories',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                              suffixText: 'kcal',
                              helperText: 'Optional',
                            ),
                            keyboardType: TextInputType.number,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            value: _preparationTime,
                            dropdownColor: context.appColors.surface,
                            decoration: InputDecoration(
                              labelText: 'Prep Time *',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                            ),
                            items: _prepTimeOptions.map((time) {
                              return DropdownMenuItem<int>(
                                value: time,
                                child: Text('$time mins'),
                              );
                            }).toList(),
                            onChanged: (value) {
                              if (value != null) {
                                setState(() => _preparationTime = value);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _estimatedTimeController,
                            decoration: InputDecoration(
                              labelText: 'Est. Delivery Time',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                              suffixText: 'mins',
                              helperText: 'e.g., 25-35',
                            ),
                            keyboardType: TextInputType.text,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextFormField(
                            controller: _sortOrderController,
                            decoration: InputDecoration(
                              labelText: 'Sort Order',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                              helperText: 'Lower = first',
                            ),
                            keyboardType: TextInputType.number,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _buildSectionHeader('Category', Icons.category),
                    const SizedBox(height: 12),
                    CategoryDropdown(
                      selectedId: _selectedCategoryId,
                      userScope: userScope,
                      onChanged: (id) =>
                          setState(() => _selectedCategoryId = id),
                    ),
                    const SizedBox(height: 24),
                    _buildSectionHeader('Media', Icons.image),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            controller: _imageUrlController,
                            decoration: InputDecoration(
                              labelText: 'Image URL',
                              border: OutlineInputBorder(),
                              filled: true,
                              fillColor: context.appColors.surfaceSubtle,
                            ),
                            onChanged: _handleMenuImageUrlChanged,
                          ),
                        ),
                        const SizedBox(width: 12),
                        ElevatedButton.icon(
                          onPressed: _isLoading ? null : _uploadMenuImage,
                          icon: const Icon(Icons.cloud_upload, size: 18),
                          label: const Text('Upload'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF8AB4F8),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _buildSectionHeader('Branch Assignment', Icons.business),
                    const SizedBox(height: 12),
                    if (isSuperAdmin || userScope.branchIds.length > 1)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.grey[50],
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.grey[300]!),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.business,
                                    color: Color(0xFF8AB4F8), size: 20),
                                const SizedBox(width: 8),
                                const Text(
                                  'Select Branches',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  '${_selectedBranchIds.length} selected',
                                  style: TextStyle(
                                    color: const Color(0xFF8AB4F8),
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            ElevatedButton(
                              onPressed: _showMultiSelect,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF8AB4F8),
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8)),
                                minimumSize: const Size(double.infinity, 44),
                              ),
                              child: const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.business_outlined, size: 18),
                                  SizedBox(width: 8),
                                  Text('Choose Branches'),
                                ],
                              ),
                            ),
                            if (_selectedBranchIds.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: _selectedBranchIds.map((branchId) {
                                  return Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF8AB4F8)
                                          .withOpacity(0.1),
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                          color: const Color(0xFF8AB4F8)
                                              .withOpacity(0.3)),
                                    ),
                                    child: Text(
                                      branchId,
                                      style: const TextStyle(
                                        color: Color(0xFF8AB4F8),
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ],
                          ],
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.blue[50],
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.blue[100]!),
                        ),
                        child: Row(
                          children: [
                            Icon(Icons.business,
                                color: Colors.blue[600], size: 20),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Auto-assigned Branch',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: Colors.blue[800],
                                    ),
                                  ),
                                  Text(
                                    _firstScopedBranch(userScope) != null
                                        ? _firstScopedBranch(userScope)!
                                        : 'Not assigned',
                                    style: TextStyle(
                                      color: Colors.blue[600],
                                      fontSize: 14,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 24),
                    _buildSectionHeader('Variants', Icons.tune),
                    const SizedBox(height: 12),
                    ..._variants.asMap().entries.map((entry) {
                      return _buildVariantField(entry.value, entry.key);
                    }),
                    if (_variants.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: Colors.grey[50],
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.grey[300]!),
                        ),
                        child: const Center(
                          child: Text(
                            'No variants added',
                            style: TextStyle(color: Colors.grey),
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    ElevatedButton.icon(
                      onPressed: _addVariant,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add Variant'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF8AB4F8),
                        foregroundColor: Colors.white,
                        minimumSize: const Size(double.infinity, 44),
                      ),
                    ),
                    const SizedBox(height: 24),
                    _buildSectionHeader('Tags & Attributes', Icons.local_offer),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.grey[50],
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey[300]!),
                      ),
                      child: Column(
                        children: [
                          // Veg/Non-Veg Toggle with visual indicator
                          Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: _isVeg
                                  ? Colors.green.withOpacity(0.1)
                                  : Colors.red.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: _isVeg ? Colors.green : Colors.red,
                                width: 1.5,
                              ),
                            ),
                            child: SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Row(
                                children: [
                                  Container(
                                    width: 20,
                                    height: 20,
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color:
                                            _isVeg ? Colors.green : Colors.red,
                                        width: 2,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Center(
                                      child: Container(
                                        width: 10,
                                        height: 10,
                                        decoration: BoxDecoration(
                                          color: _isVeg
                                              ? Colors.green
                                              : Colors.red,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    _isVeg ? 'Vegetarian' : 'Non-Vegetarian',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: _isVeg
                                          ? Colors.green[700]
                                          : Colors.red[700],
                                    ),
                                  ),
                                ],
                              ),
                              value: _isVeg,
                              onChanged: (val) {
                                setState(() {
                                  _isVeg = val;
                                  _tags['Vegetarian'] = val;
                                });
                              },
                              activeColor: Colors.green,
                              inactiveTrackColor: Colors.red.withOpacity(0.3),
                            ),
                          ),
                          _buildToggleRow(
                              'Healthy Item', _isHealthy, Icons.fitness_center,
                              (val) {
                            setState(() {
                              _isHealthy = val;
                              _tags['Healthy'] = val;
                            });
                          }),
                          _buildToggleRow('Spicy Item', _isSpicy,
                              Icons.local_fire_department, (val) {
                            setState(() {
                              _isSpicy = val;
                              _tags['Spicy'] = val;
                            });
                          }),
                          _buildToggleRow(
                              'Popular Item',
                              _isPopular,
                              Icons.star,
                              (val) => setState(() => _isPopular = val)),
                          _buildToggleRow(
                              'Available',
                              _isAvailable,
                              Icons.check_circle,
                              (val) => setState(() => _isAvailable = val)),
                          Container(
                            margin: const EdgeInsets.only(top: 8),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: _effectiveOutOfStock
                                  ? (_effectiveAutoOutOfStock
                                      ? Colors.red[50]
                                      : Colors.orange[50])
                                  : Colors.grey[50],
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: _effectiveOutOfStock
                                    ? (_effectiveAutoOutOfStock
                                        ? Colors.red
                                        : Colors.orange)
                                    : Colors.grey[300]!,
                              ),
                            ),
                            child: SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Row(
                                children: [
                                  Icon(
                                    Icons.inventory_2,
                                    color: _effectiveOutOfStock
                                        ? (_effectiveAutoOutOfStock
                                            ? Colors.red
                                            : Colors.orange)
                                        : Colors.grey[600],
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Out of Stock',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            color: _effectiveOutOfStock
                                                ? (_effectiveAutoOutOfStock
                                                    ? Colors.red
                                                    : Colors.orange)
                                                : Colors.grey[800],
                                          ),
                                        ),
                                        Text(
                                          _effectiveAutoOutOfStock
                                              ? (_autoOutOfStockReason
                                                          ?.isNotEmpty ==
                                                      true
                                                  ? 'Auto: $_autoOutOfStockReason'
                                                  : 'Auto: ingredient stock is blocking this dish')
                                              : _isOutOfStock
                                                  ? 'This item will be hidden from ${_firstScopedBranch(userScope) ?? "current branch"}'
                                                  : 'Item is available for order',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: _effectiveOutOfStock
                                                ? (_effectiveAutoOutOfStock
                                                    ? Colors.red[700]
                                                    : Colors.orange[700])
                                                : Colors.grey[600],
                                          ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              value: _effectiveOutOfStock,
                              onChanged: (val) {
                                if (!val && _effectiveAutoOutOfStock) {
                                  final hadManualOverride = _isOutOfStock;
                                  setState(() => _isOutOfStock = false);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        hadManualOverride
                                            ? 'Manual override removed. This dish will stay out of stock until ingredients are restocked.'
                                            : 'This dish is controlled by ingredient stock. Restock the ingredient to make it available.',
                                      ),
                                    ),
                                  );
                                  return;
                                }
                                setState(() => _isOutOfStock = val);
                              },
                              activeColor: Colors.orange,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // ✅ Apply to All Branches toggle
                    const SizedBox(height: 16),
                    Container(
                      decoration: BoxDecoration(
                        color: _isGlobal
                            ? Colors.blue.withOpacity(0.06)
                            : Colors.grey.withOpacity(0.04),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _isGlobal
                              ? Colors.blue.withOpacity(0.25)
                              : Colors.grey.withOpacity(0.15),
                        ),
                      ),
                      child: SwitchListTile.adaptive(
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 6),
                        secondary: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: (_isGlobal ? Colors.blue : Colors.grey)
                                .withOpacity(0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            _isGlobal ? Icons.public : Icons.store_outlined,
                            color: _isGlobal ? Colors.blue : Colors.grey,
                            size: 20,
                          ),
                        ),
                        title: Text(
                          _isGlobal ? 'All Branches' : 'Branch-Specific',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            color: _isGlobal ? Colors.blue.shade800 : null,
                          ),
                        ),
                        subtitle: Text(
                          _isGlobal
                              ? 'Shared across all branches. New branches will inherit this item automatically.'
                              : 'Only visible to the selected branch(es).',
                          style: TextStyle(
                            fontSize: 12,
                            color: _isGlobal
                                ? Colors.blue.shade600
                                : Colors.grey.shade600,
                          ),
                        ),
                        value: _isGlobal,
                        activeColor: Colors.blue,
                        onChanged: (v) => setState(() => _isGlobal = v),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed:
                          _isLoading ? null : () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                        side: BorderSide(color: colors.border),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: const Text('Cancel'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _saveMenuItem,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.buttonText,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: _isLoading
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor:
                                    AlwaysStoppedAnimation(colors.buttonText),
                              ),
                            )
                          : Text(_isEdit ? 'Update Item' : 'Add Item'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// _OosChip
// ─────────────────────────────────────────────────────────────────────────────

/// Pill-shaped OOS indicator used inside menu item card tag rows.
///
/// Colour coding:
/// - Orange  → manually marked out of stock by staff (all tiers)
/// - Red     → ingredient-based auto-OOS (Elite / Custom tier only)
class _OosChip extends StatelessWidget {
  final OutOfStockReason reason;

  const _OosChip({required this.reason});

  @override
  Widget build(BuildContext context) {
    if (reason == OutOfStockReason.none) return const SizedBox.shrink();

    final isManual = reason == OutOfStockReason.manual;
    final color = isManual ? Colors.orange.shade700 : Colors.red;
    final label = isManual ? 'OUT OF STOCK' : 'OUT OF STOCK \u00b7 AUTO';
    final icon =
        isManual ? Icons.do_not_disturb_on_outlined : Icons.inventory_2;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
