import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../main.dart';
import '../services/profile/profile_service.dart';
import '../services/upload/image_upload_service.dart';
import '../theme/app_theme_tokens.dart';
import '../utils/responsive_helper.dart';
import 'AppErrorDialog.dart';
import 'Authorization.dart';
import 'SafeNetworkAvatar.dart';
import 'pos_touch_keyboard.dart';

class ProfileEditorDialog extends StatefulWidget {
  final UserScopeService userScope;

  const ProfileEditorDialog({
    super.key,
    required this.userScope,
  });

  static Future<void> show(BuildContext context) {
    final scope = context.read<UserScopeService>();
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ProfileEditorDialog(userScope: scope),
    );
  }

  @override
  State<ProfileEditorDialog> createState() => _ProfileEditorDialogState();
}

class _ProfileEditorDialogState extends State<ProfileEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  final _profileService = ProfileService();
  final _imageUploadService = ImageUploadService();

  late final TextEditingController _nameCtrl;
  late final TextEditingController _phoneCtrl;
  late final TextEditingController _qidCtrl;
  late final TextEditingController _passportCtrl;

  String _profileImageUrl = '';
  Map<String, dynamic>? _profileImageMeta;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final scope = widget.userScope;
    _nameCtrl = TextEditingController(text: scope.displayName);
    _phoneCtrl = TextEditingController(text: scope.phone);
    _qidCtrl = TextEditingController(text: scope.qid);
    _passportCtrl = TextEditingController(text: scope.passportNumber);
    _profileImageUrl = scope.profileImageUrl;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _qidCtrl.dispose();
    _passportCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickProfileImage() async {
    if (_saving) return;
    final staffId = widget.userScope.staffDocumentId.trim();
    if (staffId.isEmpty) {
      await showAppErrorDialog(
        context,
        Exception('Your staff profile could not be identified.'),
      );
      return;
    }

    final result = await _imageUploadService.pickCompressAndUploadImage(
      context: context,
      storageFolder: 'staff_profiles/$staffId',
      filePrefix: 'avatar',
      quality: 82,
      maxWidth: 720,
      maxHeight: 720,
      maxFileSizeBytes: 800 * 1024,
      uploadMessage: 'Preparing your profile photo...',
    );
    if (result == null || !mounted) return;
    setState(() {
      _profileImageUrl = result.downloadUrl;
      _profileImageMeta = result.toFirestore();
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() => _saving = true);
    try {
      await _profileService.updateCurrentProfile(
        scope: widget.userScope,
        name: _nameCtrl.text,
        phone: _phoneCtrl.text,
        qid: _qidCtrl.text,
        passportNumber: _passportCtrl.text,
        profileImageUrl: _profileImageUrl,
        profileImageMeta: _profileImageMeta,
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      final successColor = context.appColors.success;
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(
          content: const Text('Profile updated successfully.'),
          backgroundColor: successColor,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (mounted) {
        await showAppErrorDialog(context, e);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final scope = widget.userScope;

    const dialogInset = EdgeInsets.symmetric(horizontal: 24, vertical: 20);
    return Dialog(
      insetPadding: dialogInset,
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: ResponsiveHelper.dialogConstraints(
          context,
          maxWidth: 720,
          maxHeight: 760,
          insetPadding: dialogInset,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildHeader(context, colors, scope),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 20),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildIdentityCard(colors, scope),
                        const SizedBox(height: 20),
                        _buildEditableFields(colors),
                        const SizedBox(height: 18),
                        _buildPosPinCard(context, colors, scope),
                        const SizedBox(height: 18),
                        _buildProtectedFields(colors, scope),
                      ],
                    ),
                  ),
                ),
              ),
              _buildFooter(context, colors),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppThemeColors colors,
    UserScopeService scope,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 22, 18, 18),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Edit Profile',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                      ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Update your personal profile details.',
                  style: TextStyle(color: colors.textSecondary),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close_rounded),
            color: colors.textSecondary,
            tooltip: 'Close',
          ),
        ],
      ),
    );
  }

  Widget _buildIdentityCard(AppThemeColors colors, UserScopeService scope) {
    final initials = _initials(_nameCtrl.text.isNotEmpty
        ? _nameCtrl.text
        : (scope.userEmail.isNotEmpty
            ? scope.userEmail
            : scope.userIdentifier));

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Stack(
            children: [
              SafeNetworkAvatar(
                imageUrl: _profileImageUrl,
                radius: 42,
                backgroundColor: colors.surfaceSubtle,
                iconColor: colors.primary,
                fallbackText: initials,
              ),
              Positioned(
                right: 0,
                bottom: 0,
                child: Tooltip(
                  message: 'Change photo',
                  child: InkWell(
                    onTap: _saving ? null : _pickProfileImage,
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: colors.primary,
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.surface, width: 2),
                      ),
                      child: Icon(
                        Icons.photo_camera_outlined,
                        size: 16,
                        color: colors.onPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _nameCtrl.text.trim().isEmpty
                      ? 'Your profile'
                      : _nameCtrl.text.trim(),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  scope.userEmail.isNotEmpty
                      ? scope.userEmail
                      : scope.userIdentifier,
                  style: TextStyle(color: colors.textSecondary),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _infoChip(colors, _formatRole(scope.role)),
                    _infoChip(colors, _branchSummary(scope.branchIds)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditableFields(AppThemeColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(colors, 'Editable Details'),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final twoColumns = constraints.maxWidth >= 620;
            final fields = [
              _field(
                colors: colors,
                controller: _nameCtrl,
                label: 'Full Name',
                icon: Icons.badge_outlined,
                validator: _validateName,
                onChanged: (_) => setState(() {}),
              ),
              _field(
                colors: colors,
                controller: _phoneCtrl,
                label: 'Phone',
                icon: Icons.phone_outlined,
                keyboardType: TextInputType.phone,
                validator: _validatePhone,
              ),
              _field(
                colors: colors,
                controller: _qidCtrl,
                label: 'QID',
                icon: Icons.credit_card_outlined,
                validator: (value) => _validateOptionalLength(value, 'QID'),
              ),
              _field(
                colors: colors,
                controller: _passportCtrl,
                label: 'Passport Number',
                icon: Icons.book_outlined,
                validator: (value) =>
                    _validateOptionalLength(value, 'Passport number'),
              ),
            ];

            if (!twoColumns) {
              return Column(
                children: fields
                    .map((field) => Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: field,
                        ))
                    .toList(),
              );
            }

            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: fields
                  .map((field) => SizedBox(
                        width: (constraints.maxWidth - 12) / 2,
                        child: field,
                      ))
                  .toList(),
            );
          },
        ),
      ],
    );
  }

  Widget _buildProtectedFields(AppThemeColors colors, UserScopeService scope) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(colors, 'Protected Account Details'),
          const SizedBox(height: 10),
          Text(
            'Email, role, permissions, salary, active status, and branch access are managed by admins from HR.',
            style: TextStyle(color: colors.textSecondary, height: 1.35),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _infoChip(colors,
                  scope.userEmail.isEmpty ? 'No email' : scope.userEmail),
              _infoChip(colors, _formatRole(scope.role)),
              _infoChip(colors, _branchSummary(scope.branchIds)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context, AppThemeColors colors) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: _saving
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.onPrimary,
                    ),
                  )
                : const Icon(Icons.save_outlined, size: 18),
            label: Text(_saving ? 'Saving...' : 'Save Profile'),
            style: FilledButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              disabledBackgroundColor: colors.surfaceSubtle,
              disabledForegroundColor: colors.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required AppThemeColors colors,
    required TextEditingController controller,
    required String label,
    required IconData icon,
    TextInputType? keyboardType,
    String? Function(String?)? validator,
    ValueChanged<String>? onChanged,
  }) {
    return TextFormField(
      controller: controller,
      enabled: !_saving,
      keyboardType: keyboardType,
      validator: validator,
      onChanged: onChanged,
      style: TextStyle(color: colors.textPrimary),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: colors.textMuted),
        filled: true,
        fillColor: colors.surface,
      ),
    );
  }

  Future<void> _showPosPinSetupDialog(
    BuildContext context,
    UserScopeService scope,
  ) async {
    final pinCtrl = TextEditingController();
    bool obscure = true;
    bool savingPin = false;
    String? pinError;

    final staffId = scope.staffDocumentId.trim().isNotEmpty
        ? scope.staffDocumentId.trim()
        : scope.userEmail.trim().toLowerCase();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setPinState) {
          final colors = ctx.appColors;
          return AlertDialog(
            backgroundColor: colors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Row(
              children: [
                Icon(Icons.pin_rounded, color: colors.primary),
                const SizedBox(width: 10),
                const Expanded(child: Text('Set My POS Login PIN')),
              ],
            ),
            content: SizedBox(
              width: 340,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Choose a 4-6 digit PIN to log in quickly on touchscreen POS terminals.',
                      style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: pinCtrl,
                      obscureText: obscure,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 6,
                        color: colors.textPrimary,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      onChanged: (_) => setPinState(() => pinError = null),
                      decoration: InputDecoration(
                        labelText: 'New POS PIN (4-6 digits)',
                        filled: true,
                        fillColor: colors.surfaceRaised,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        suffixIcon: IconButton(
                          onPressed: () => setPinState(() => obscure = !obscure),
                          icon: Icon(
                            obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                    ),
                    if (pinError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        pinError!,
                        style: TextStyle(fontSize: 12, color: colors.danger),
                      ),
                    ],
                    const SizedBox(height: 12),
                    PosTouchNumpad(
                      controller: pinCtrl,
                      allowDecimal: false,
                      maxLength: 6,
                      replaceDefaultZero: false,
                      hideDotInIntMode: true,
                      compact: true,
                      onChanged: (_) => setPinState(() => pinError = null),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: savingPin ? null : () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: savingPin
                    ? null
                    : () async {
                        final clean = pinCtrl.text.trim();
                        if (!RegExp(r'^\d{4,6}$').hasMatch(clean)) {
                          setPinState(() => pinError = 'Enter 4 to 6 digits.');
                          return;
                        }
                        setPinState(() {
                          savingPin = true;
                          pinError = null;
                        });
                        try {
                          await context.read<AuthService>().setStaffPosPin(
                                staffId: staffId,
                                pin: clean,
                              );
                          if (!ctx.mounted) return;
                          Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: const Text('POS Login PIN updated.'),
                                backgroundColor: context.appColors.success,
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          }
                        } catch (e) {
                          if (!ctx.mounted) return;
                          setPinState(() {
                            savingPin = false;
                            pinError = e.toString().replaceFirst('Exception: ', '');
                          });
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                ),
                child: Text(savingPin ? 'Saving...' : 'Save PIN'),
              ),
            ],
          );
        },
      ),
    );
    pinCtrl.dispose();
  }

  Widget _buildPosPinCard(
    BuildContext context,
    AppThemeColors colors,
    UserScopeService scope,
  ) {
    final canSetPin = scope.staffDocumentId.trim().isNotEmpty ||
        scope.userEmail.trim().isNotEmpty;
    if (!canSetPin) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.pin_rounded, color: colors.primary, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Quick POS Login PIN',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Use a 4-6 digit PIN on touchscreen POS terminals instead of email & password.',
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          ElevatedButton.icon(
            onPressed: _saving
                ? null
                : () => _showPosPinSetupDialog(context, scope),
            icon: const Icon(Icons.dialpad_rounded, size: 16),
            label: const Text('Set / Change PIN'),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(AppThemeColors colors, String text) {
    return Text(
      text,
      style: TextStyle(
        color: colors.textPrimary,
        fontWeight: FontWeight.w800,
        fontSize: 14,
      ),
    );
  }

  Widget _infoChip(AppThemeColors colors, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: colors.primary.withValues(alpha: 0.18)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.primary,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
    );
  }

  String? _validateName(String? value) {
    final text = (value ?? '').trim();
    if (text.length < 2) return 'Name must be at least 2 characters.';
    if (text.length > 80) return 'Name must be 80 characters or less.';
    return null;
  }

  String? _validatePhone(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return null;
    if (!RegExp(r'^[0-9+\-\s()]{6,20}$').hasMatch(text)) {
      return 'Enter a valid phone number.';
    }
    return null;
  }

  String? _validateOptionalLength(String? value, String label) {
    if ((value ?? '').trim().length > 40) {
      return '$label must be 40 characters or less.';
    }
    return null;
  }

  String _initials(String value) {
    final parts = value
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first.runes.take(2).map(String.fromCharCode).join();
    }
    return parts
        .take(2)
        .map((part) => String.fromCharCode(part.runes.first))
        .join();
  }

  String _formatRole(String role) {
    final normalized = role.trim().replaceAll('_', ' ');
    if (normalized.isEmpty || normalized == 'unknown') return 'Staff';
    return normalized
        .split(' ')
        .where((part) => part.isNotEmpty)
        .map((part) => part[0].toUpperCase() + part.substring(1))
        .join(' ');
  }

  String _branchSummary(List<String> branchIds) {
    if (branchIds.isEmpty) return 'No branch';
    if (branchIds.length == 1) return branchIds.first;
    return '${branchIds.length} branches';
  }
}
