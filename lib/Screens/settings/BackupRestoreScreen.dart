// lib/Screens/settings/BackupRestoreScreen.dart
//
// Enterprise-grade Backup & Restore screen with branch isolation,
// responsive multi-column layout, real-time progress streaming,
// manifest preview/unlock, and robust error recovery.

import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/backup/backup_manifest.dart';
import '../../services/backup/backup_restore_service.dart';
import '../../services/backup/backup_schedule_service.dart';
import '../../services/backup/backup_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';

class BackupRestoreScreen extends StatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  Map<String, dynamic>? _lastBackup;
  BackupScheduleFrequency _scheduleFreq = BackupScheduleFrequency.disabled;
  List<Map<String, String>> _branches = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    final info = await BackupService.lastBackupInfo();
    final freq = await BackupScheduleService.loadFrequency();
    List<Map<String, String>> branchesList = [];

    try {
      final snap = await FirebaseFirestore.instance.collection('Branch').get();
      branchesList = snap.docs.map((d) {
        final data = d.data();
        final name = (data['branchName'] ?? data['name'] ?? d.id).toString();
        return {'id': d.id, 'name': name};
      }).toList();
    } catch (e) {
      debugPrint('[BackupRestoreScreen] Error loading branches: $e');
    }

    if (mounted) {
      setState(() {
        _lastBackup = info;
        _scheduleFreq = freq;
        _branches = branchesList;
        _loading = false;
      });
    }
  }

  void _startCreateBackup() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _CreateBackupDialog(
        branches: _branches,
        onCompleted: (result) {
          if (result.success) _loadState();
        },
      ),
    );
  }

  void _startRestore() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: true,
        dialogTitle: 'Select a .zayka_backup file',
      );
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.first;
      final path = file.path;
      final bytes = file.bytes;
      if (path == null && (bytes == null || bytes.isEmpty)) {
        _showError('Could not access the selected file.');
        return;
      }

      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => _RestoreDialog(
          filePath: path,
          fileBytes: bytes,
          fileName: file.name,
          branches: _branches,
        ),
      );
    } catch (e) {
      _showError('File picker error: $e');
    }
  }

  void _openScheduleSettings() {
    showDialog(
      context: context,
      builder: (ctx) => _ScheduleDialog(
        currentFreq: _scheduleFreq,
        branches: _branches,
        onSaved: (freq) {
          setState(() => _scheduleFreq = freq);
        },
      ),
    );
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isLarge = ResponsiveHelper.isLargeWorkspace(context);

    return Container(
      color: colors.pageBackground,
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: isLarge ? 28 : 16,
                vertical: isLarge ? 20 : 16,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1400),
                  child: isLarge
                      ? _buildLargeScreenLayout(colors)
                      : _buildMobileLayout(colors),
                ),
              ),
            ),
    );
  }

  Widget _buildLargeScreenLayout(AppThemeColors colors) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Left Column (Operations)
        Expanded(
          flex: 6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ActionCard(
                icon: Icons.cloud_download_outlined,
                iconColor: colors.info,
                title: 'Create Local Backup',
                subtitle:
                    'Extracts Firestore collections (all or branch-specific), applies GZip compression, and downloads an AES-256 encrypted file directly to your device.',
                buttonLabel: 'Configure & Start Backup',
                buttonColor: colors.info,
                onTap: _startCreateBackup,
                colors: colors,
              ),
              const SizedBox(height: 20),
              _ActionCard(
                icon: Icons.restore_outlined,
                iconColor: colors.warning,
                title: 'Restore Database from Backup',
                subtitle:
                    'Select a .zayka_backup file from your local storage to preview records, unlock with password, and batch-import back into Firestore.',
                buttonLabel: 'Select File & Restore',
                buttonColor: colors.warning,
                onTap: _startRestore,
                colors: colors,
                isDestructive: true,
              ),
            ],
          ),
        ),
        const SizedBox(width: 24),
        // Right Column (Status & Settings)
        Expanded(
          flex: 5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _BackupStatusCard(lastBackup: _lastBackup, colors: colors),
              const SizedBox(height: 20),
              _ScheduleCard(
                freq: _scheduleFreq,
                colors: colors,
                onTap: _openScheduleSettings,
              ),
              const SizedBox(height: 20),
              _InfoBox(colors: colors),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout(AppThemeColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _BackupStatusCard(lastBackup: _lastBackup, colors: colors),
        const SizedBox(height: 20),
        _ActionCard(
          icon: Icons.cloud_download_outlined,
          iconColor: colors.info,
          title: 'Create Local Backup',
          subtitle: 'Save an encrypted snapshot of your data (all or by branch) to this device.',
          buttonLabel: 'Create Backup',
          buttonColor: colors.info,
          onTap: _startCreateBackup,
          colors: colors,
        ),
        const SizedBox(height: 20),
        _ActionCard(
          icon: Icons.restore_outlined,
          iconColor: colors.warning,
          title: 'Restore from Backup',
          subtitle: 'Pick a .zayka_backup file, unlock with password, and import data.',
          buttonLabel: 'Restore Backup',
          buttonColor: colors.warning,
          onTap: _startRestore,
          colors: colors,
          isDestructive: true,
        ),
        const SizedBox(height: 20),
        _ScheduleCard(
          freq: _scheduleFreq,
          colors: colors,
          onTap: _openScheduleSettings,
        ),
        const SizedBox(height: 24),
        _InfoBox(colors: colors),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// STATUS CARD
// ─────────────────────────────────────────────────────────────────────────────

class _BackupStatusCard extends StatelessWidget {
  const _BackupStatusCard({required this.lastBackup, required this.colors});
  final Map<String, dynamic>? lastBackup;
  final AppThemeColors colors;

  @override
  Widget build(BuildContext context) {
    final hasBackup = lastBackup != null;
    final time = lastBackup?['time'] as DateTime?;
    final docCount = (lastBackup?['docCount'] as int?) ?? 0;
    final path = lastBackup?['path'] as String?;
    final branch = lastBackup?['branch'] as String?;

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: hasBackup
              ? colors.success.withValues(alpha: 0.4)
              : colors.warning.withValues(alpha: 0.4),
        ),
        boxShadow: colors.panelShadow(blur: 12, y: 4),
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: (hasBackup ? colors.success : colors.warning)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  hasBackup ? Icons.verified_outlined : Icons.warning_amber_outlined,
                  color: hasBackup ? colors.success : colors.warning,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      hasBackup ? 'Latest Local Snapshot' : 'No Local Snapshot Found',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      hasBackup && time != null
                          ? 'Saved on ${DateFormat('dd MMM yyyy, HH:mm').format(time.toLocal())}'
                          : 'Create a backup to protect your operations against data loss.',
                      style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (hasBackup) ...[
            const SizedBox(height: 16),
            Divider(height: 1, color: colors.border),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Total Stored Records',
                        style: TextStyle(color: colors.textMuted, fontSize: 11)),
                    const SizedBox(height: 2),
                    Text('$docCount Documents',
                        style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700)),
                  ],
                ),
                if (branch != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('Branch Scope',
                          style: TextStyle(color: colors.textMuted, fontSize: 11)),
                      const SizedBox(height: 2),
                      Text(branch,
                          style: TextStyle(
                              color: colors.primary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                if (path != null && !kIsWeb && File(path).existsSync())
                  OutlinedButton.icon(
                    icon: const Icon(Icons.share_outlined, size: 16),
                    label: const Text('Share / Export'),
                    onPressed: () => Share.shareXFiles([XFile(path)]),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ACTION CARD
// ─────────────────────────────────────────────────────────────────────────────

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.buttonLabel,
    required this.buttonColor,
    required this.onTap,
    required this.colors,
    this.isDestructive = false,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final String buttonLabel;
  final Color buttonColor;
  final VoidCallback onTap;
  final AppThemeColors colors;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.border),
        boxShadow: colors.panelShadow(blur: 14, y: 4),
      ),
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: iconColor, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                          color: colors.textPrimary,
                        )),
                    const SizedBox(height: 2),
                    Text(
                      isDestructive ? 'CAUTION: Overwrite Operation' : 'Safe Snapshot',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: isDestructive ? colors.danger : colors.info,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(subtitle,
              style: TextStyle(color: colors.textSecondary, fontSize: 13, height: 1.4)),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: onTap,
              style: ElevatedButton.styleFrom(
                backgroundColor: buttonColor,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                elevation: 0,
              ),
              child: Text(buttonLabel,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
            ),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SCHEDULE CARD
// ─────────────────────────────────────────────────────────────────────────────

class _ScheduleCard extends StatelessWidget {
  const _ScheduleCard({
    required this.freq,
    required this.colors,
    required this.onTap,
  });

  final BackupScheduleFrequency freq;
  final AppThemeColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isActive = freq != BackupScheduleFrequency.disabled;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isActive ? colors.primary.withValues(alpha: 0.4) : colors.border,
          ),
          boxShadow: colors.panelShadow(blur: 12, y: 4),
        ),
        padding: const EdgeInsets.all(20),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: colors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.schedule_outlined, color: colors.primary, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Automatic Backup Schedule',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: colors.textPrimary,
                      )),
                  const SizedBox(height: 2),
                  Text(
                    isActive ? 'Active: ${freq.label}' : 'Configure auto-sync triggers',
                    style: TextStyle(
                      color: isActive ? colors.success : colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios_rounded, size: 16, color: colors.textMuted),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// INFO BOX
// ─────────────────────────────────────────────────────────────────────────────

class _InfoBox extends StatelessWidget {
  const _InfoBox({required this.colors});
  final AppThemeColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.border),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.security_rounded, color: colors.primary, size: 18),
            const SizedBox(width: 8),
            Text('Security & Storage Architecture',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: colors.textPrimary,
                )),
          ]),
          const SizedBox(height: 12),
          _bulletItem('Backups are saved as encrypted .zayka_backup files on your local device.', colors),
          _bulletItem('Keys derived via PBKDF2-SHA256 (100k rounds) + AES-256-CBC cipher.', colors),
          _bulletItem('Supports both network-wide and single-branch disaster recovery snapshots.', colors),
          _bulletItem('Zero cloud storage — snapshots never leave your physical ownership.', colors),
          _bulletItem('Restoration reconstructs Firestore Timestamps, GeoPoints, and Subcollections.', colors),
        ],
      ),
    );
  }

  Widget _bulletItem(String text, AppThemeColors colors) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('• ', style: TextStyle(color: colors.primary, fontWeight: FontWeight.bold)),
          Expanded(
            child: Text(text,
                style: TextStyle(color: colors.textMuted, fontSize: 12, height: 1.45)),
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// CREATE BACKUP DIALOG
// ─────────────────────────────────────────────────────────────────────────────

class _CreateBackupDialog extends StatefulWidget {
  const _CreateBackupDialog({required this.branches, required this.onCompleted});
  final List<Map<String, String>> branches;
  final void Function(BackupResult) onCompleted;

  @override
  State<_CreateBackupDialog> createState() => _CreateBackupDialogState();
}

class _CreateBackupDialogState extends State<_CreateBackupDialog> {
  String _dateRangeKey = 'all';
  String? _selectedBranchId; // null = all branches
  bool _useEncryption = true;
  final _passwordCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _showPassword = false;

  bool _isRunning = false;
  BackupResult? _result;
  double _progress = 0;
  String _progressLabel = '';
  StreamSubscription<BackupProgress>? _sub;

  @override
  void dispose() {
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    _sub?.cancel();
    super.dispose();
  }

  String? get _passwordError {
    if (!_useEncryption) return null;
    if (_passwordCtrl.text.length < 8) return 'Password must be at least 8 characters';
    if (_passwordCtrl.text != _confirmCtrl.text) return 'Passwords do not match';
    return null;
  }

  Future<void> _run() async {
    if (_useEncryption && _passwordError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_passwordError!)),
      );
      return;
    }

    setState(() {
      _isRunning = true;
      _progress = 0;
      _progressLabel = 'Querying collections...';
    });

    final service = BackupService();

    _sub = service.progressStream.listen((p) {
      if (!mounted) return;
      setState(() {
        _progress = p.fraction;
        _progressLabel = p.currentCollection;
      });
    });

    final dateRange = _dateRangeKey == '30'
        ? BackupDateRangeConfig.last30Days()
        : _dateRangeKey == '90'
            ? BackupDateRangeConfig.last90Days()
            : BackupDateRangeConfig.allTime;

    String? branchName;
    if (_selectedBranchId != null && _selectedBranchId != 'all') {
      branchName = widget.branches.firstWhere(
        (b) => b['id'] == _selectedBranchId,
        orElse: () => {'name': _selectedBranchId!},
      )['name'];
    }

    final result = await service.createBackup(
      dateRangeConfig: dateRange,
      password: _useEncryption ? _passwordCtrl.text : null,
      branchId: _selectedBranchId,
      branchName: branchName,
    );

    service.dispose();
    await _sub?.cancel();

    if (mounted) {
      setState(() {
        _isRunning = false;
        _result = result;
      });
      widget.onCompleted(result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: colors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(26),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: _result != null
                ? _buildResult(colors)
                : _isRunning
                    ? _buildProgress(colors)
                    : _buildForm(colors),
          ),
        ),
      ),
    );
  }

  Widget _buildForm(AppThemeColors colors) {
    return SingleChildScrollView(
      key: const ValueKey('form'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Create Database Snapshot',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              )),
          const SizedBox(height: 4),
          Text('Generates a compressed and encrypted snapshot of your database.',
              style: TextStyle(color: colors.textSecondary, fontSize: 13)),
          const SizedBox(height: 20),

          // Branch Filter
          if (widget.branches.isNotEmpty) ...[
            Text('Branch Scope',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: colors.textPrimary,
                )),
            const SizedBox(height: 8),
            DropdownButtonFormField<String?>(
              value: _selectedBranchId,
              dropdownColor: colors.surface,
              decoration: InputDecoration(
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('All Branches (Full Network Backup)'),
                ),
                ...widget.branches.map((b) => DropdownMenuItem<String?>(
                      value: b['id'],
                      child: Text(b['name'] ?? b['id']!),
                    )),
              ],
              onChanged: (val) => setState(() => _selectedBranchId = val),
            ),
            const SizedBox(height: 18),
          ],

          Text('Orders & Sales Date Range',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: colors.textPrimary,
              )),
          const SizedBox(height: 8),
          _DateRangeChips(
            value: _dateRangeKey,
            onChange: (v) => setState(() => _dateRangeKey = v),
            colors: colors,
          ),
          const SizedBox(height: 18),

          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Password Encryption',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: colors.textPrimary,
                        )),
                    Text('PBKDF2 + AES-256-CBC cipher',
                        style: TextStyle(color: colors.textMuted, fontSize: 12)),
                  ],
                ),
              ),
              Switch(
                value: _useEncryption,
                onChanged: (v) => setState(() => _useEncryption = v),
                activeColor: colors.primary,
              ),
            ],
          ),

          if (_useEncryption) ...[
            const SizedBox(height: 14),
            TextField(
              controller: _passwordCtrl,
              obscureText: !_showPassword,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Snapshot Password',
                hintText: 'Min. 8 characters',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                suffixIcon: IconButton(
                  icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _showPassword = !_showPassword),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirmCtrl,
              obscureText: !_showPassword,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Confirm Password',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                errorText: _confirmCtrl.text.isNotEmpty ? _passwordError : null,
              ),
            ),
          ],

          const SizedBox(height: 24),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text('Cancel', style: TextStyle(color: colors.textSecondary)),
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('Start Backup'),
                onPressed: _run,
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.info,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProgress(AppThemeColors colors) {
    return Column(
      key: const ValueKey('progress'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 16),
        CircularProgressIndicator(
          value: _progress > 0 ? _progress : null,
          color: colors.info,
          strokeWidth: 3.5,
        ),
        const SizedBox(height: 24),
        Text('Exporting Database...',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: colors.textPrimary)),
        const SizedBox(height: 8),
        Text(_progressLabel,
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
            textAlign: TextAlign.center),
        const SizedBox(height: 12),
        if (_progress > 0)
          Text('${(_progress * 100).toStringAsFixed(0)}%',
              style: TextStyle(color: colors.info, fontWeight: FontWeight.w800, fontSize: 22)),
        const SizedBox(height: 20),
        Text('Please do not close this window.',
            style: TextStyle(color: colors.warning, fontSize: 12, fontWeight: FontWeight.w600)),
      ],
    );
  }

  Widget _buildResult(AppThemeColors colors) {
    final success = _result!.success;
    return Column(
      key: const ValueKey('result'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 14),
        Icon(
          success ? Icons.check_circle_rounded : Icons.error_rounded,
          color: success ? colors.success : colors.danger,
          size: 60,
        ),
        const SizedBox(height: 16),
        Text(
          success ? 'Backup File Delivered!' : 'Backup Failed',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        if (success) ...[
          Text(
            '${_result!.docCount} documents across ${_result!.collectionCount} collections saved.',
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surfaceSubtle,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              children: [
                Icon(Icons.folder_zip_rounded, size: 18, color: colors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    kIsWeb
                        ? 'Downloaded to your browser\'s default Downloads folder'
                        : (_result!.filePath ?? 'Saved to storage'),
                    style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ] else
          Text(_result!.error ?? 'Unknown error occurred.',
              style: TextStyle(color: colors.danger, fontSize: 13),
              textAlign: TextAlign.center),
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// RESTORE DIALOG
// ─────────────────────────────────────────────────────────────────────────────

class _RestoreDialog extends StatefulWidget {
  const _RestoreDialog({
    this.filePath,
    this.fileBytes,
    required this.fileName,
    required this.branches,
  });

  final String? filePath;
  final Uint8List? fileBytes;
  final String fileName;
  final List<Map<String, String>> branches;

  @override
  State<_RestoreDialog> createState() => _RestoreDialogState();
}

class _RestoreDialogState extends State<_RestoreDialog> {
  final _passwordCtrl = TextEditingController();
  bool _showPassword = false;
  bool _confirmed = false;
  bool _allowCrossProject = false;
  String? _targetBranchId;
  bool _isRunning = false;
  RestoreResult? _result;
  BackupManifest? _manifest;
  String? _unlockError;
  bool _isUnlocking = false;
  double _progress = 0;
  String _progressLabel = '';
  StreamSubscription<BackupProgress>? _sub;

  @override
  void initState() {
    super.initState();
    _sniffManifest();
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _sniffManifest() async {
    setState(() {
      _isUnlocking = true;
      _unlockError = null;
    });

    try {
      final service = BackupRestoreService();
      final m = await service.readManifest(
        file: widget.filePath != null ? File(widget.filePath!) : null,
        bytes: widget.fileBytes,
        password: _passwordCtrl.text.isNotEmpty ? _passwordCtrl.text : null,
      );
      if (mounted) {
        setState(() {
          _manifest = m;
          _isUnlocking = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _unlockError = e.toString().replaceFirst('Exception: ', '');
          _isUnlocking = false;
        });
      }
    }
  }

  Future<void> _runRestore() async {
    setState(() {
      _isRunning = true;
      _progress = 0;
      _progressLabel = 'Restoring database records...';
    });

    final service = BackupRestoreService();
    _sub = service.progressStream.listen((p) {
      if (!mounted) return;
      setState(() {
        _progress = p.fraction;
        _progressLabel = p.currentCollection;
      });
    });

    final result = await service.restore(
      file: widget.filePath != null ? File(widget.filePath!) : null,
      bytes: widget.fileBytes,
      password: _passwordCtrl.text.isNotEmpty ? _passwordCtrl.text : null,
      allowCrossProject: _allowCrossProject,
      targetBranchId: _targetBranchId,
    );

    service.dispose();
    await _sub?.cancel();

    if (mounted) {
      setState(() {
        _isRunning = false;
        _result = result;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: colors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Padding(
          padding: const EdgeInsets.all(26),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: _result != null
                ? _buildResult(colors)
                : _isRunning
                    ? _buildProgress(colors)
                    : _buildConfirm(colors),
          ),
        ),
      ),
    );
  }

  Widget _buildConfirm(AppThemeColors colors) {
    final isEncryptedAndLocked = _manifest?.isEncrypted == true && (_manifest?.totalDocuments ?? 0) == 0;

    return SingleChildScrollView(
      key: const ValueKey('confirm'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: colors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.restore_page_rounded, color: colors.warning, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Database Restore Verification',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: colors.textPrimary,
                        )),
                    Text(widget.fileName,
                        style: TextStyle(color: colors.textMuted, fontSize: 12),
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Locked with Password state
          if (isEncryptedAndLocked) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colors.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(Icons.lock_outline_rounded, color: colors.info, size: 18),
                    const SizedBox(width: 8),
                    Text('Encrypted Snapshot',
                        style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w700,
                            fontSize: 13)),
                  ]),
                  const SizedBox(height: 8),
                  Text('Enter the snapshot password to inspect contents and restore.',
                      style: TextStyle(color: colors.textSecondary, fontSize: 12)),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passwordCtrl,
                    obscureText: !_showPassword,
                    decoration: InputDecoration(
                      labelText: 'Snapshot Password',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      suffixIcon: IconButton(
                        icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                        onPressed: () => setState(() => _showPassword = !_showPassword),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_unlockError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(_unlockError!, style: TextStyle(color: colors.danger, fontSize: 12)),
                    ),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      icon: _isUnlocking
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.key_rounded, size: 16),
                      label: const Text('Unlock & Inspect Manifest'),
                      onPressed: _isUnlocking ? null : _sniffManifest,
                    ),
                  ),
                ],
              ),
            ),
          ] else if (_manifest != null) ...[
            _buildManifestInfo(colors),
          ],

          const SizedBox(height: 14),

          // Target Branch Mapping
          if (widget.branches.isNotEmpty) ...[
            Text('Target Branch Scope',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: colors.textPrimary,
                )),
            const SizedBox(height: 6),
            DropdownButtonFormField<String?>(
              value: _targetBranchId,
              dropdownColor: colors.surface,
              decoration: InputDecoration(
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Preserve Original Branch Mapping'),
                ),
                ...widget.branches.map((b) => DropdownMenuItem<String?>(
                      value: b['id'],
                      child: Text('Map all records to: ${b['name']}'),
                    )),
              ],
              onChanged: (val) => setState(() => _targetBranchId = val),
            ),
            const SizedBox(height: 14),
          ],

          // Warning box
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.danger.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.danger.withValues(alpha: 0.3)),
            ),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: colors.danger, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Restoration overwrites matching Firestore records with snapshot data.',
                    style: TextStyle(color: colors.danger, fontSize: 12.5, height: 1.35),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          if (_manifest != null && _manifest!.projectId.isNotEmpty) ...[
            GestureDetector(
              onTap: () => setState(() => _allowCrossProject = !_allowCrossProject),
              child: Row(
                children: [
                  Checkbox(
                    value: _allowCrossProject,
                    onChanged: (v) => setState(() => _allowCrossProject = v ?? false),
                    activeColor: colors.primary,
                  ),
                  Expanded(
                    child: Text(
                      'Allow cross-project import (if restoring to a test/staging instance).',
                      style: TextStyle(color: colors.textSecondary, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],

          GestureDetector(
            onTap: () => setState(() => _confirmed = !_confirmed),
            child: Row(
              children: [
                Checkbox(
                  value: _confirmed,
                  onChanged: (v) => setState(() => _confirmed = v ?? false),
                  activeColor: colors.warning,
                ),
                Expanded(
                  child: Text(
                    'I confirm and wish to execute this restoration.',
                    style: TextStyle(color: colors.textPrimary, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text('Cancel', style: TextStyle(color: colors.textSecondary)),
              ),
              const SizedBox(width: 12),
              ElevatedButton.icon(
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: const Text('Execute Restore'),
                onPressed: (_confirmed && !isEncryptedAndLocked) ? _runRestore : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: colors.warning,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildManifestInfo(AppThemeColors colors) {
    final m = _manifest!;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        children: [
          _manifestRow('Created Date', DateFormat('dd MMM yyyy, HH:mm').format(m.createdAt.toLocal()), colors),
          _manifestRow('Total Records', '${m.totalDocuments} Documents (${m.totalCollections} Collections)', colors),
          _manifestRow('Branch Scope', m.branchName ?? 'All Branches (Network-wide)', colors),
          _manifestRow('Source Project', m.projectId.isEmpty ? 'Generic' : m.projectId, colors),
          _manifestRow('Encrypted', m.isEncrypted ? 'Yes (AES-256-CBC)' : 'No', colors),
        ],
      ),
    );
  }

  Widget _manifestRow(String label, String value, AppThemeColors colors) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(color: colors.textMuted, fontSize: 12)),
          Text(value, style: TextStyle(color: colors.textPrimary, fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildProgress(AppThemeColors colors) {
    return Column(
      key: const ValueKey('progress'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 16),
        CircularProgressIndicator(
          value: _progress > 0 ? _progress : null,
          color: colors.warning,
          strokeWidth: 3.5,
        ),
        const SizedBox(height: 24),
        Text('Restoring Firestore Records...',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: colors.textPrimary)),
        const SizedBox(height: 8),
        Text(_progressLabel,
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
            textAlign: TextAlign.center),
        const SizedBox(height: 12),
        if (_progress > 0)
          Text('${(_progress * 100).toStringAsFixed(0)}%',
              style: TextStyle(color: colors.warning, fontWeight: FontWeight.w800, fontSize: 22)),
        const SizedBox(height: 20),
        Text('Please do not close this window.',
            style: TextStyle(color: colors.warning, fontSize: 12, fontWeight: FontWeight.w600)),
      ],
    );
  }

  Widget _buildResult(AppThemeColors colors) {
    final success = _result!.success;
    return Column(
      key: const ValueKey('result'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 14),
        Icon(
          success ? Icons.check_circle_rounded : Icons.error_rounded,
          color: success ? colors.success : colors.danger,
          size: 60,
        ),
        const SizedBox(height: 16),
        Text(
          success ? 'Database Restored Successfully!' : 'Restoration Failed',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w800,
            color: colors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        if (success)
          Text('${_result!.documentsWritten} documents successfully batch-imported.',
              style: TextStyle(color: colors.textSecondary, fontSize: 13))
        else
          Text(_result!.error ?? 'Unknown error occurred.',
              style: TextStyle(color: colors.danger, fontSize: 13),
              textAlign: TextAlign.center),
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// SCHEDULE DIALOG
// ─────────────────────────────────────────────────────────────────────────────

class _ScheduleDialog extends StatefulWidget {
  const _ScheduleDialog({
    required this.currentFreq,
    required this.branches,
    required this.onSaved,
  });

  final BackupScheduleFrequency currentFreq;
  final List<Map<String, String>> branches;
  final void Function(BackupScheduleFrequency) onSaved;

  @override
  State<_ScheduleDialog> createState() => _ScheduleDialogState();
}

class _ScheduleDialogState extends State<_ScheduleDialog> {
  late BackupScheduleFrequency _freq;
  String _dateRangeKey = 'all';
  String? _selectedBranchId;
  final _passwordCtrl = TextEditingController();
  bool _showPassword = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _freq = widget.currentFreq;
    _loadConfig();
  }

  @override
  void dispose() {
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadConfig() async {
    final config = await BackupScheduleService.loadAutoConfig();
    if (mounted) {
      setState(() {
        _passwordCtrl.text = config['password'] ?? '';
        _dateRangeKey = config['dateRange'] ?? 'all';
        _selectedBranchId = config['branchId'];
      });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await BackupScheduleService.saveFrequency(_freq);
    await BackupScheduleService.saveAutoConfig(
      password: _passwordCtrl.text.isNotEmpty ? _passwordCtrl.text : null,
      dateRangeKey: _dateRangeKey,
      branchId: _selectedBranchId,
    );
    if (mounted) {
      widget.onSaved(_freq);
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: colors.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(26),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Automatic Backup Frequency',
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      color: colors.textPrimary,
                    )),
                const SizedBox(height: 20),

                Text('Trigger Frequency',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: colors.textPrimary,
                    )),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: BackupScheduleFrequency.values.map((f) {
                    final selected = f == _freq;
                    return ChoiceChip(
                      label: Text(f.label),
                      selected: selected,
                      onSelected: (_) => setState(() => _freq = f),
                      selectedColor: colors.primary.withValues(alpha: 0.2),
                      labelStyle: TextStyle(
                        color: selected ? colors.primary : colors.textSecondary,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.normal,
                      ),
                    );
                  }).toList(),
                ),

                if (_freq != BackupScheduleFrequency.disabled) ...[
                  const SizedBox(height: 20),
                  if (widget.branches.isNotEmpty) ...[
                    Text('Branch Scope',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: colors.textPrimary,
                        )),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String?>(
                      value: _selectedBranchId,
                      dropdownColor: colors.surface,
                      decoration: InputDecoration(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('All Branches (Network-wide)'),
                        ),
                        ...widget.branches.map((b) => DropdownMenuItem<String?>(
                              value: b['id'],
                              child: Text(b['name'] ?? b['id']!),
                            )),
                      ],
                      onChanged: (val) => setState(() => _selectedBranchId = val),
                    ),
                    const SizedBox(height: 20),
                  ],

                  Text('Orders Date Filter',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: colors.textPrimary,
                      )),
                  const SizedBox(height: 8),
                  _DateRangeChips(
                    value: _dateRangeKey,
                    onChange: (v) => setState(() => _dateRangeKey = v),
                    colors: colors,
                  ),
                  const SizedBox(height: 20),
                  Text('Snapshot Password (optional)',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: colors.textPrimary,
                      )),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _passwordCtrl,
                    obscureText: !_showPassword,
                    decoration: InputDecoration(
                      hintText: 'Leave empty for unencrypted snapshot',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                      suffixIcon: IconButton(
                        icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                        onPressed: () => setState(() => _showPassword = !_showPassword),
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text('Cancel', style: TextStyle(color: colors.textSecondary)),
                    ),
                    const SizedBox(width: 12),
                    ElevatedButton(
                      onPressed: _saving ? null : _save,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      child: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Text('Save Configuration', style: TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// DATE RANGE CHIPS
// ─────────────────────────────────────────────────────────────────────────────

class _DateRangeChips extends StatelessWidget {
  const _DateRangeChips({
    required this.value,
    required this.onChange,
    required this.colors,
  });

  final String value;
  final void Function(String) onChange;
  final AppThemeColors colors;

  @override
  Widget build(BuildContext context) {
    const options = [
      ('30', 'Last 30 days'),
      ('90', 'Last 90 days'),
      ('all', 'All time snapshot'),
    ];
    return Wrap(
      spacing: 8,
      children: options.map((opt) {
        final selected = value == opt.$1;
        return ChoiceChip(
          label: Text(opt.$2),
          selected: selected,
          onSelected: (_) => onChange(opt.$1),
          selectedColor: colors.info.withValues(alpha: 0.18),
          labelStyle: TextStyle(
            color: selected ? colors.info : colors.textSecondary,
            fontWeight: selected ? FontWeight.w700 : FontWeight.normal,
          ),
        );
      }).toList(),
    );
  }
}
