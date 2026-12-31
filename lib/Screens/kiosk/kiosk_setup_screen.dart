// lib/Screens/kiosk/kiosk_setup_screen.dart
// Standalone Kiosk device setup & staff sign-in screen.
// Shown on first boot, when signed out, or after a manager exits kiosk mode.
// Once signed in and a branch is bound, subsequent reloads auto-resume
// straight into CustomerKioskScreen.

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final _pinCtrl = TextEditingController();
  bool _usePinMode = true;
  bool _obscurePassword = true;
  bool _obscurePin = true;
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
    _pinCtrl.dispose();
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
    final normalizedRole = scope.role
        .toLowerCase()
        .replaceAll('-', '_')
        .replaceAll(' ', '_')
        .trim();
    return scope.isSuperAdmin ||
        scope.isDevAdmin ||
        normalizedRole == 'branch_admin' ||
        normalizedRole == 'branchadmin' ||
        normalizedRole == 'admin' ||
        normalizedRole == 'branch_manager' ||
        normalizedRole == 'branchmanager' ||
        normalizedRole == 'manager' ||
        scope.can(Permissions.canManageSettings);
  }

  Future<void> _signInWithPin() async {
    if (_isBusy) return;
    final cleanPin = _pinCtrl.text.trim();
    if (!RegExp(r'^\d{4,6}$').hasMatch(cleanPin)) {
      setState(() => _error = 'Enter your 4 to 6 digit Manager / Admin PIN.');
      return;
    }

    setState(() {
      _isBusy = true;
      _error = null;
    });

    try {
      if (kIsWeb) {
        await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
      }

      final fn = FirebaseFunctions.instanceFor(region: 'us-central1');
      final callable = fn.httpsCallable(
        'loginWithPosPin',
        options: HttpsCallableOptions(timeout: const Duration(seconds: 25)),
      );

      HttpsCallableResult<Map<String, dynamic>>? result;
      for (var attempt = 1; attempt <= 2; attempt++) {
        try {
          result = await callable.call<Map<String, dynamic>>({'pin': cleanPin});
          break;
        } on FirebaseFunctionsException catch (e) {
          final transient = e.code == 'unavailable' ||
              e.code == 'deadline-exceeded' ||
              e.code == 'aborted';
          if (attempt < 2 && transient) {
            await Future<void>.delayed(const Duration(milliseconds: 400));
            continue;
          }
          rethrow;
        }
      }

      final token = result?.data['customToken']?.toString().trim() ?? '';
      if (token.isEmpty) {
        throw Exception(
          'PIN sign-in did not return a valid session. Please try again or use Email & Password.',
        );
      }

      final cred = await FirebaseAuth.instance
          .signInWithCustomToken(token)
          .timeout(const Duration(seconds: 20));
      if (!mounted) return;
      final scope = context.read<UserScopeService>();
      final ok = await scope.loadUserScope(cred.user);
      if (!mounted) return;
      if (!ok) {
        await FirebaseAuth.instance.signOut();
        await scope.clearScope();
        if (!mounted) return;
        setState(() {
          _pinCtrl.clear();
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
          _pinCtrl.clear();
          _error =
              'Access denied. Only a Manager or Admin PIN can set up this kiosk.';
          _isBusy = false;
        });
        return;
      }
      _pinCtrl.clear();
      setState(() => _isBusy = false);
      await _loadBranchesAndSettings();
    } on FirebaseFunctionsException catch (e) {
      if (!mounted) return;
      final msg = (e.message ?? '').trim();
      setState(() {
        _pinCtrl.clear();
        _error = msg.isNotEmpty
            ? msg
            : 'Invalid PIN. Please enter your Manager or Admin PIN.';
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pinCtrl.clear();
        _error = e.toString().replaceFirst('Exception: ', '');
        _isBusy = false;
      });
    }
  }

  void _onPinDigit(String digit) {
    if (_isBusy || _pinCtrl.text.length >= 6) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pinCtrl.text = '${_pinCtrl.text}$digit';
      _error = null;
    });
  }

  void _onPinBackspace() {
    if (_isBusy || _pinCtrl.text.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pinCtrl.text = _pinCtrl.text.substring(0, _pinCtrl.text.length - 1);
      _error = null;
    });
  }

  void _onPinClear() {
    if (_isBusy || _pinCtrl.text.isEmpty) return;
    HapticFeedback.selectionClick();
    setState(() {
      _pinCtrl.clear();
      _error = null;
    });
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
              'Access denied. Only a Manager or Admin account can configure this kiosk.';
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
    final isSignedIn =
        user != null && scope.isLoaded && _hasKioskSetupAccess(scope);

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
        if (_usePinMode) _buildPinForm() else _buildEmailPasswordForm(),
        const SizedBox(height: 12),
        Center(
          child: TextButton.icon(
            onPressed: _isBusy
                ? null
                : () {
                    setState(() {
                      _usePinMode = !_usePinMode;
                      _error = null;
                    });
                  },
            icon: Icon(
              _usePinMode ? Icons.email_outlined : Icons.pin_outlined,
              size: 17,
              color: Colors.black54,
            ),
            label: Text(
              _usePinMode
                  ? 'Use Email & Password instead'
                  : 'Use Manager / Admin PIN instead',
              style: const TextStyle(
                color: Colors.black54,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPinForm() {
    final pinText = _pinCtrl.text;
    final canSubmit = !_isBusy && pinText.length >= 4 && pinText.length <= 6;

    Widget keypadButton({
      required String label,
      IconData? icon,
      required VoidCallback onTap,
      Color? bgColor,
      Color? fgColor,
    }) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Material(
            color: bgColor ?? const Color(0xFFF6F6F6),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: _isBusy ? null : onTap,
              child: Container(
                height: 58,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.black.withValues(alpha: 0.06),
                  ),
                ),
                child: icon != null
                    ? Icon(icon, size: 22, color: fgColor ?? const Color(0xFF1F2937))
                    : Text(
                        label,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: fgColor ?? const Color(0xFF1A1A1A),
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Enter your Manager or Admin PIN',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: Color(0xFF374151),
          ),
        ),
        const SizedBox(height: 12),
        // PIN display box (dots or digits toggle)
        Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: pinText.isNotEmpty
                  ? KioskBrandTheme.primaryRed.withValues(alpha: 0.45)
                  : const Color(0xFFE5E7EB),
              width: 1.5,
            ),
          ),
          child: Row(
            children: [
              const Icon(Icons.lock_outline_rounded,
                  size: 19, color: Colors.black45),
              Expanded(
                child: Center(
                  child: pinText.isEmpty
                      ? const Text(
                          '4–6 digit PIN',
                          style: TextStyle(
                            fontSize: 15,
                            color: Colors.black38,
                            fontWeight: FontWeight.w600,
                          ),
                        )
                      : (_obscurePin
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: List.generate(
                                pinText.length,
                                (_) => Container(
                                  width: 13,
                                  height: 13,
                                  margin: const EdgeInsets.symmetric(horizontal: 6),
                                  decoration: const BoxDecoration(
                                    color: Color(0xFF1A1A1A),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                            )
                          : Text(
                              pinText.split('').join('  '),
                              style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 2,
                                color: Color(0xFF1A1A1A),
                              ),
                            )),
                ),
              ),
              IconButton(
                onPressed: () => setState(() => _obscurePin = !_obscurePin),
                icon: Icon(
                  _obscurePin
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                  color: Colors.black45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IgnorePointer(
          ignoring: _isBusy,
          child: Opacity(
            opacity: _isBusy ? 0.55 : 1.0,
            child: Column(
              children: [
                Row(children: [
                  keypadButton(label: '1', onTap: () => _onPinDigit('1')),
                  keypadButton(label: '2', onTap: () => _onPinDigit('2')),
                  keypadButton(label: '3', onTap: () => _onPinDigit('3')),
                ]),
                Row(children: [
                  keypadButton(label: '4', onTap: () => _onPinDigit('4')),
                  keypadButton(label: '5', onTap: () => _onPinDigit('5')),
                  keypadButton(label: '6', onTap: () => _onPinDigit('6')),
                ]),
                Row(children: [
                  keypadButton(label: '7', onTap: () => _onPinDigit('7')),
                  keypadButton(label: '8', onTap: () => _onPinDigit('8')),
                  keypadButton(label: '9', onTap: () => _onPinDigit('9')),
                ]),
                Row(children: [
                  keypadButton(
                    label: 'CLR',
                    onTap: _onPinClear,
                    bgColor: const Color(0xFFFEF2F2),
                    fgColor: KioskBrandTheme.primaryRed,
                  ),
                  keypadButton(label: '0', onTap: () => _onPinDigit('0')),
                  keypadButton(
                    label: 'DEL',
                    icon: Icons.backspace_outlined,
                    onTap: _onPinBackspace,
                    bgColor: const Color(0xFFF3F4F6),
                    fgColor: const Color(0xFF374151),
                  ),
                ]),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            onPressed: canSubmit ? _signInWithPin : null,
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
              _isBusy ? 'Verifying PIN…' : 'Sign In with PIN',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: KioskBrandTheme.primaryRed,
              disabledBackgroundColor: _isBusy
                  ? KioskBrandTheme.primaryRed.withValues(alpha: 0.72)
                  : Colors.grey.shade300,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmailPasswordForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _emailCtrl,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          enabled: !_isBusy,
          decoration: InputDecoration(
            labelText: 'Manager / Admin Email',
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
