// lib/Screens/kiosk/kiosk_setup_screen.dart
// Standalone Kiosk device setup & staff sign-in screen.
// Shown on first boot, when signed out, or after a manager exits kiosk mode.
// Once signed in and a branch is bound, subsequent reloads auto-resume
// straight into CustomerKioskScreen.

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../../Widgets/Permissions.dart';
import '../../constants.dart';
import '../../services/core/user_scope_service.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import 'kiosk_brand_theme.dart';

class KioskSetupScreen extends StatefulWidget {
  final String? initialBranchId;
  final String? initialError;
  final Future<void> Function(String branchId, KioskSettings settings)
      onLaunchKiosk;

  const KioskSetupScreen({
    super.key,
    this.initialBranchId,
    this.initialError,
    required this.onLaunchKiosk,
  });

  @override
  State<KioskSetupScreen> createState() => _KioskSetupScreenState();
}

class _KioskSetupScreenState extends State<KioskSetupScreen> {
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  bool _obscurePassword = true;
  bool _isBusy = false;
  String? _error;

  String? _selectedBranchId;
  List<_BranchOption> _branches = const [];
  bool _loadingBranches = false;
  KioskSettings? _previewSettings;
  bool _checkingSettings = false;
  String _releaseLabel = '';

  @override
  void initState() {
    super.initState();
    _error = widget.initialError;
    _selectedBranchId = (widget.initialBranchId ?? '').trim().isEmpty
        ? null
        : widget.initialBranchId!.trim();
    _loadReleaseInfo();
    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      _loadBranchesAndSettings();
    }
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadReleaseInfo() async {
    if (!kIsWeb) return;
    try {
      final res = await http
          .get(Uri.parse('/release.json?t=${DateTime.now().millisecondsSinceEpoch}'))
          .timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return;
      final raw = jsonDecode(res.body);
      if (raw is Map && mounted) {
        final v = (raw['version'] ?? '').toString().trim();
        final b = (raw['buildId'] ?? '').toString().trim();
        if (v.isNotEmpty || b.isNotEmpty) {
          setState(() => _releaseLabel = 'v$v • $b');
        }
      }
    } catch (_) {}
  }

  bool _hasKioskSetupAccess(UserScopeService scope) {
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        scope.role == 'branch_admin' ||
        scope.role == 'admin' ||
        scope.can(Permissions.canManageSettings);
  }

  Future<void> _signIn() async {
    if (_isBusy) return;
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Please enter staff email and password.');
      return;
    }

    setState(() {
      _isBusy = true;
      _error = null;
    });

    try {
      final cred = await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      if (!mounted) return;
      final scope = context.read<UserScopeService>();
      final ok = await scope.loadUserScope(cred.user);
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _error = scope.errorMessage.isNotEmpty
              ? scope.errorMessage
              : 'Could not load staff permissions.';
          _isBusy = false;
        });
        return;
      }
      if (!_hasKioskSetupAccess(scope)) {
        await FirebaseAuth.instance.signOut();
        await scope.clearScope();
        if (!mounted) return;
        setState(() {
          _error =
              'Access denied. Manager or Branch Admin permissions are required to configure this kiosk.';
          _isBusy = false;
        });
        return;
      }
      _passwordCtrl.clear();
      setState(() => _isBusy = false);
      await _loadBranchesAndSettings();
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      String msg = 'Sign-in failed. Please check credentials and try again.';
      if (e.code == 'wrong-password' ||
          e.code == 'invalid-credential' ||
          e.code == 'user-not-found') {
        msg = 'Invalid email or password.';
      } else if (e.code == 'too-many-requests') {
        msg = 'Too many failed attempts. Please wait and try again.';
      } else if (e.code == 'network-request-failed') {
        msg = 'Network error. Please check the internet connection.';
      }
      setState(() {
        _error = msg;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _isBusy = false;
      });
    }
  }

  Future<void> _signOut() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _error = null;
    });
    try {
      final scope = context.read<UserScopeService>();
      await FirebaseAuth.instance.signOut();
      await scope.clearScope();
      if (!mounted) return;
      setState(() {
        _branches = const [];
        _previewSettings = null;
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Sign-out failed: $e';
        _isBusy = false;
      });
    }
  }

  Future<void> _loadBranchesAndSettings() async {
    final scope = context.read<UserScopeService>();
    if (!_hasKioskSetupAccess(scope)) return;

    setState(() {
      _loadingBranches = true;
      _error = null;
    });

    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionBranch)
          .get();
      final isGlobal = scope.isSuperAdmin || scope.isDevAdmin;
      final allowed = scope.branchIds.toSet();
      final options = <_BranchOption>[];
      for (final doc in snap.docs) {
        if (!isGlobal && !allowed.contains(doc.id)) continue;
        final data = doc.data();
        final name = (data['name'] ?? doc.id).toString().trim();
        final isOpen = data['isOpen'] != false;
        options.add(_BranchOption(id: doc.id, name: name, isOpen: isOpen));
      }
      options.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

      if (!mounted) return;
      String? nextSelected = _selectedBranchId;
      if (nextSelected == null || !options.any((b) => b.id == nextSelected)) {
        nextSelected = options.length == 1
            ? options.first.id
            : (options.isNotEmpty ? options.first.id : null);
      }
      setState(() {
        _branches = options;
        _selectedBranchId = nextSelected;
        _loadingBranches = false;
      });
      if (nextSelected != null) {
        await _checkBranchSettings(nextSelected);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingBranches = false;
        _error = 'Could not load branches: $e';
      });
    }
  }

  Future<void> _checkBranchSettings(String branchId) async {
    setState(() {
      _checkingSettings = true;
      _previewSettings = null;
    });
    try {
      final settings =
          await CustomerKioskService.instance.getSettings(branchId: branchId);
      if (!mounted || _selectedBranchId != branchId) return;
      setState(() {
        _previewSettings = settings;
        _checkingSettings = false;
      });
    } catch (e) {
      if (!mounted || _selectedBranchId != branchId) return;
      setState(() {
        _checkingSettings = false;
        _error = 'Could not load kiosk settings for this branch: $e';
      });
    }
  }

  Future<void> _launch() async {
    if (_isBusy) return;
    final branchId = (_selectedBranchId ?? '').trim();
    if (branchId.isEmpty) {
      setState(() => _error = 'Please select a branch first.');
      return;
    }

    setState(() {
      _isBusy = true;
      _error = null;
    });

    try {
      final settings =
          await CustomerKioskService.instance.getSettings(branchId: branchId);
      if (!settings.kioskEnabled) {
        throw Exception(
          'Kiosk mode is disabled for this branch. Enable it in Admin → Kiosk Settings first.',
        );
      }
      if (!mounted) return;
      await widget.onLaunchKiosk(branchId, settings);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _isBusy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final scope = context.watch<UserScopeService>();
    final isSignedIn = user != null && scope.isLoaded;

    return Scaffold(
      backgroundColor: KioskBrandTheme.creamCanvas,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Container(
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: Colors.black.withValues(alpha: 0.06)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 28,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildHeader(),
                    const SizedBox(height: 24),
                    if (_error != null && _error!.isNotEmpty) ...[
                      _buildErrorBanner(_error!),
                      const SizedBox(height: 16),
                    ],
                    if (!isSignedIn)
                      _buildSignInForm()
                    else
                      _buildBranchSetup(scope),
                    if (_releaseLabel.isNotEmpty) ...[
                      const SizedBox(height: 20),
                      Text(
                        _releaseLabel,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.black45,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      children: [
        Container(
          width: 72,
          height: 72,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: KioskBrandTheme.primaryRed.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Image.asset(
            'assets/chowking.webp',
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) => const Icon(
              Icons.touch_app_rounded,
              color: KioskBrandTheme.primaryRed,
              size: 36,
            ),
          ),
        ),
        const SizedBox(height: 14),
        const Text(
          'Chowking Kiosk',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w900,
            color: Color(0xFF1A1A1A),
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Standalone Self-Service Terminal Setup',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            color: Colors.black54,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _buildErrorBanner(String message) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline_rounded,
              color: KioskBrandTheme.primaryRed, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFF991B1B),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSignInForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _emailCtrl,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          enabled: !_isBusy,
          decoration: InputDecoration(
            labelText: 'Manager / Staff Email',
            prefixIcon: const Icon(Icons.email_outlined),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _passwordCtrl,
          obscureText: _obscurePassword,
          enabled: !_isBusy,
          onSubmitted: (_) => _signIn(),
          decoration: InputDecoration(
            labelText: 'Password',
            prefixIcon: const Icon(Icons.lock_outline_rounded),
            suffixIcon: IconButton(
              icon: Icon(
                _obscurePassword
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
              ),
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
            ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            onPressed: _isBusy ? null : _signIn,
            icon: _isBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.login_rounded, color: Colors.white),
            label: Text(
              _isBusy ? 'Signing In…' : 'Sign In to Configure Kiosk',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: KioskBrandTheme.primaryRed,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBranchSetup(UserScopeService scope) {
    final selectedBranch = _branches
        .where((b) => b.id == _selectedBranchId)
        .cast<_BranchOption?>()
        .firstOrNull;
    final kioskDisabled =
        _previewSettings != null && !_previewSettings!.kioskEnabled;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Row(
            children: [
              const Icon(Icons.verified_user_outlined,
                  size: 18, color: Color(0xFF16A34A)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  scope.displayName.isNotEmpty
                      ? '${scope.displayName} (${scope.userEmail})'
                      : scope.userEmail,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1F2937),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (_loadingBranches)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_branches.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              'No branches are assigned to this account.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.black54),
            ),
          )
        else ...[
          DropdownButtonFormField<String>(
            value: _selectedBranchId,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Select Kiosk Branch',
              prefixIcon: const Icon(Icons.store_mall_directory_outlined),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
            ),
            items: _branches
                .map(
                  (b) => DropdownMenuItem<String>(
                    value: b.id,
                    child: Text(
                      b.isOpen ? b.name : '${b.name} (Closed)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(),
            onChanged: _isBusy
                ? null
                : (val) {
                    if (val == null) return;
                    setState(() {
                      _selectedBranchId = val;
                      _error = null;
                    });
                    _checkBranchSettings(val);
                  },
          ),
          const SizedBox(height: 14),
          if (_checkingSettings)
            const LinearProgressIndicator(minHeight: 3)
          else if (_previewSettings != null)
            _buildReadinessSummary(selectedBranch, _previewSettings!),
        ],
        const SizedBox(height: 20),
        SizedBox(
          height: 54,
          child: ElevatedButton.icon(
            onPressed: (_isBusy ||
                    _loadingBranches ||
                    _selectedBranchId == null ||
                    kioskDisabled)
                ? null
                : _launch,
            icon: _isBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.play_arrow_rounded, color: Colors.white),
            label: Text(
              _isBusy ? 'Launching…' : 'LAUNCH KIOSK',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: KioskBrandTheme.primaryRed,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextButton.icon(
          onPressed: _isBusy ? null : _signOut,
          icon: const Icon(Icons.logout_rounded, size: 18),
          label: const Text('Sign Out & Change Account'),
        ),
      ],
    );
  }

  Widget _buildReadinessSummary(
      _BranchOption? branch, KioskSettings settings) {
    final enabled = settings.kioskEnabled;
    final open = branch?.isOpen ?? true;
    final oos = settings.isOutOfService;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        children: [
          _statusRow(
            'Kiosk Mode',
            enabled ? 'Enabled' : 'Disabled in Admin',
            enabled ? const Color(0xFF16A34A) : KioskBrandTheme.primaryRed,
          ),
          const SizedBox(height: 6),
          _statusRow(
            'Branch Status',
            open ? 'Open' : 'Currently Closed',
            open ? const Color(0xFF16A34A) : const Color(0xFFD97706),
          ),
          if (oos) ...[
            const SizedBox(height: 6),
            _statusRow(
              'Maintenance',
              'Out-of-Service overlay active',
              const Color(0xFFD97706),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusRow(String label, String value, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12.5,
            color: Colors.black54,
            fontWeight: FontWeight.w600,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: 12.5,
            color: color,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

class _BranchOption {
  final String id;
  final String name;
  final bool isOpen;
  const _BranchOption({
    required this.id,
    required this.name,
    required this.isOpen,
  });
}
