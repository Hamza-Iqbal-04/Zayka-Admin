// lib/Screens/kiosk/kiosk_launch_dialog.dart
// Manager authentication dialog to LAUNCH the customer kiosk.
// Reuses the same Firebase re-auth pattern as the exit dialog.

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/Permissions.dart';
import '../../main.dart'; // UserScopeService
import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import 'customer_kiosk_screen.dart';

class KioskLaunchDialog extends StatefulWidget {
  const KioskLaunchDialog({super.key});

  @override
  State<KioskLaunchDialog> createState() => _KioskLaunchDialogState();
}

class _KioskLaunchDialogState extends State<KioskLaunchDialog> {
  static const int _maxAttempts = 3;
  static const int _lockoutSeconds = 30;

  static int _globalFailedAttempts = 0;
  static DateTime? _globalLockoutUntil;

  // Form state
  String? _selectedBranchId;
  KioskOrderType _orderType = KioskOrderType.takeaway;
  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;

  // Auth state
  bool _isLoading = false;
  String? _errorMessage;
  int _lockoutSecondsRemaining = 0;
  Timer? _lockoutTimer;

  bool get _isLocked => _lockoutSecondsRemaining > 0;

  @override
  void initState() {
    super.initState();
    // Pre-select branch if user has exactly one
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scope = context.read<UserScopeService>();
      if (scope.branchIds.length == 1) {
        setState(() => _selectedBranchId = scope.branchIds.first);
      }
    });

    if (_globalLockoutUntil != null) {
      final now = DateTime.now();
      if (_globalLockoutUntil!.isAfter(now)) {
        _startLockout();
      } else {
        _globalFailedAttempts = 0;
        _globalLockoutUntil = null;
      }
    }
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _lockoutTimer?.cancel();
    super.dispose();
  }

  Future<void> _launch() async {
    if (_isLocked || _isLoading) return;

    if (_selectedBranchId == null || _selectedBranchId!.isEmpty) {
      setState(() => _errorMessage = 'Please select a branch.');
      return;
    }

    final password = _passwordController.text.trim();
    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter your manager password.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.email == null) {
        throw Exception('You must be signed in to launch kiosk mode.');
      }

      final cred = EmailAuthProvider.credential(
        email: user.email!,
        password: password,
      );
      await user.reauthenticateWithCredential(cred);

      if (!mounted) return;

      final userScope = context.read<UserScopeService>();
      if (!userScope.can(Permissions.canManageSettings)) {
        throw Exception('Access denied. Manager permissions required.');
      }

      final settings = await CustomerKioskService.instance.getSettings(
        branchId: _selectedBranchId,
      );
      if (!settings.kioskEnabled) {
        throw Exception('Kiosk mode is disabled for this branch. Enable it in Kiosk Settings first.');
      }
      if (!mounted) return;

      context.read<CustomerKioskProvider>().activate(
            branchId: _selectedBranchId!,
            orderType: _orderType,
            settings: settings,
          );

      // ── Close dialog ──
      Navigator.of(context).pop();

      // ── Push kiosk fullscreen route ──
      Navigator.of(context).push(
        PageRouteBuilder(
          pageBuilder: (_, __, ___) => ChangeNotifierProvider.value(
            value: context.read<CustomerKioskProvider>(),
            child: const CustomerKioskScreen(),
          ),
          transitionDuration: const Duration(milliseconds: 400),
          transitionsBuilder: (_, anim, __, child) => FadeTransition(
            opacity: anim,
            child: child,
          ),
        ),
      );
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      _globalFailedAttempts++;

      String msg;
      switch (e.code) {
        case 'wrong-password':
        case 'invalid-credential':
          msg = 'Incorrect password. '
              '${_maxAttempts - _globalFailedAttempts} attempt(s) remaining.';
          break;
        case 'too-many-requests':
          msg = 'Too many attempts. Please try again later.';
          break;
        default:
          msg = 'Authentication failed. Try again.';
      }

      if (_globalFailedAttempts >= _maxAttempts) {
        _startLockout();
        msg = 'Too many failed attempts. Locked for $_lockoutSeconds seconds.';
      }

      setState(() {
        _isLoading = false;
        _errorMessage = msg;
        _passwordController.clear();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString().replaceAll('Exception:', '').trim();
      });
    }
  }

  void _startLockout() {
    _globalLockoutUntil ??= DateTime.now().add(const Duration(seconds: _lockoutSeconds));
    _lockoutSecondsRemaining = _globalLockoutUntil!.difference(DateTime.now()).inSeconds;
    if (_lockoutSecondsRemaining <= 0) {
       _globalFailedAttempts = 0;
       _globalLockoutUntil = null;
       return;
    }
    
    _lockoutTimer?.cancel();
    _lockoutTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _lockoutSecondsRemaining = _globalLockoutUntil!.difference(DateTime.now()).inSeconds;
      });
      if (_lockoutSecondsRemaining <= 0) {
        timer.cancel();
        setState(() {
          _globalFailedAttempts = 0;
          _globalLockoutUntil = null;
          _errorMessage = null;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final email = user?.email ?? '';
    final scope = context.read<UserScopeService>();
    final branchFilter = context.read<BranchFilterService>();

    return Dialog(
      backgroundColor: const Color(0xFF1A1A1A),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Header ──
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                          colors: [Color(0xFF4F8EF7), Color(0xFF7B52E8)]),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(Icons.tablet_android_rounded,
                        color: Colors.white, size: 24),
                  ),
                  const SizedBox(width: 14),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Customer Kiosk',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'Manager authentication required',
                        style: TextStyle(
                          color: Color(0xFF888888),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 24),

              // ── Branch selector ──
              _label('Branch'),
              const SizedBox(height: 6),
              _BranchDropdown(
                branchIds: scope.branchIds,
                branchFilter: branchFilter,
                selectedBranchId: _selectedBranchId,
                onChanged: (id) => setState(() => _selectedBranchId = id),
                enabled: !_isLoading && !_isLocked,
              ),
              const SizedBox(height: 16),

              // ── Default order type ──
              _label('Default Order Type'),
              const SizedBox(height: 8),
              Row(
                children: [
                  _OrderTypePill(
                    label: 'Takeaway',
                    icon: Icons.takeout_dining_rounded,
                    selected: _orderType == KioskOrderType.takeaway,
                    onTap: () => setState(
                        () => _orderType = KioskOrderType.takeaway),
                  ),
                  const SizedBox(width: 10),
                  _OrderTypePill(
                    label: 'Dine In',
                    icon: Icons.restaurant_rounded,
                    selected: _orderType == KioskOrderType.dineIn,
                    onTap: () =>
                        setState(() => _orderType = KioskOrderType.dineIn),
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // ── Manager email ──
              _label('Manager Account'),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.person_outline_rounded,
                        color: Color(0xFF4F8EF7), size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        email.isEmpty ? 'Not signed in' : email,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 14),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // ── Password ──
              _label('Manager Password'),
              const SizedBox(height: 6),
              TextField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                enabled: !_isLocked && !_isLoading,
                onSubmitted: (_) => _launch(),
                style:
                    const TextStyle(color: Colors.white, fontSize: 15),
                decoration: InputDecoration(
                  hintText: 'Enter your account password',
                  hintStyle: TextStyle(
                      color: Colors.white.withValues(alpha: 0.3),
                      fontSize: 14),
                  prefixIcon: const Icon(Icons.key_rounded,
                      color: Color(0xFF4F8EF7), size: 20),
                  suffixIcon: GestureDetector(
                    onTap: () => setState(
                        () => _obscurePassword = !_obscurePassword),
                    child: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      color: Colors.white.withValues(alpha: 0.4),
                      size: 20,
                    ),
                  ),
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.05),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                        color: Colors.white.withValues(alpha: 0.1)),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                        color: Colors.white.withValues(alpha: 0.1)),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                        color: Color(0xFF4F8EF7), width: 1.5),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 14),
                ),
              ),

              // ── Lockout ──
              if (_isLocked) ...[
                const SizedBox(height: 14),
                _buildLockoutBanner(),
              ],

              // ── Error ──
              if (_errorMessage != null && !_isLocked) ...[
                const SizedBox(height: 12),
                _buildErrorBanner(_errorMessage!),
              ],

              const SizedBox(height: 24),

              // ── Buttons ──
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isLoading
                          ? null
                          : () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                        padding:
                            const EdgeInsets.symmetric(vertical: 14),
                        side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.2)),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Cancel',
                          style: TextStyle(color: Colors.white)),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed:
                          _isLocked || _isLoading ? null : _launch,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        shadowColor: Colors.transparent,
                        disabledBackgroundColor:
                            Colors.white.withValues(alpha: 0.08),
                        padding: EdgeInsets.zero,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Ink(
                        decoration: BoxDecoration(
                          gradient: (_isLocked || _isLoading)
                              ? null
                              : const LinearGradient(colors: [
                                  Color(0xFF4F8EF7),
                                  Color(0xFF7B52E8),
                                ]),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Container(
                          alignment: Alignment.center,
                          padding:
                              const EdgeInsets.symmetric(vertical: 14),
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      color: Colors.white,
                                      strokeWidth: 2),
                                )
                              : const Text(
                                  'Launch Kiosk',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 15,
                                  ),
                                ),
                        ),
                      ),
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

  Widget _label(String text) {
    return Text(
      text,
      style: TextStyle(
          color: Colors.white.withValues(alpha: 0.5),
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5),
    );
  }

  Widget _buildLockoutBanner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF57F17).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: const Color(0xFFF9A825).withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.timer_outlined,
              color: Color(0xFFF9A825), size: 18),
          const SizedBox(width: 8),
          Text(
            'Locked — retry in $_lockoutSecondsRemaining seconds',
            style: const TextStyle(color: Color(0xFFF9A825), fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String msg) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFB71C1C).withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: const Color(0xFFEF5350).withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded,
              color: Color(0xFFEF9A9A), size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg,
                style: const TextStyle(
                    color: Color(0xFFEF9A9A), fontSize: 13)),
          ),
        ],
      ),
    );
  }
}

// ── Branch Dropdown ───────────────────────────────────────────────────────────

class _BranchDropdown extends StatelessWidget {
  final List<String> branchIds;
  final BranchFilterService branchFilter;
  final String? selectedBranchId;
  final ValueChanged<String?> onChanged;
  final bool enabled;

  const _BranchDropdown({
    required this.branchIds,
    required this.branchFilter,
    required this.selectedBranchId,
    required this.onChanged,
    required this.enabled,
  });

  @override
  Widget build(BuildContext context) {
    if (branchIds.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          'No branches assigned to your account.',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.4)),
        ),
      );
    }

    return DropdownButtonFormField<String>(
      value: selectedBranchId,
      hint: Text('Select branch',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.4))),
      onChanged: enabled ? onChanged : null,
      dropdownColor: const Color(0xFF252525),
      style: const TextStyle(color: Colors.white, fontSize: 14),
      icon: const Icon(Icons.keyboard_arrow_down_rounded,
          color: Color(0xFF4F8EF7)),
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.store_rounded,
            color: Color(0xFF4F8EF7), size: 18),
        filled: true,
        fillColor: Colors.white.withValues(alpha: 0.05),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 4),
      ),
      items: branchIds.map((id) {
        final name = branchFilter.getBranchName(id);
        return DropdownMenuItem<String>(
          value: id,
          child: Text(name.isEmpty ? id : name),
        );
      }).toList(),
    );
  }
}

// ── Order Type Pill ───────────────────────────────────────────────────────────

class _OrderTypePill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _OrderTypePill({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF4F8EF7).withValues(alpha: 0.15)
              : Colors.white.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected
                ? const Color(0xFF4F8EF7)
                : Colors.white.withValues(alpha: 0.08),
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                color: selected
                    ? const Color(0xFF4F8EF7)
                    : Colors.white.withValues(alpha: 0.4),
                size: 18),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: selected
                    ? const Color(0xFF4F8EF7)
                    : Colors.white.withValues(alpha: 0.6),
                fontWeight:
                    selected ? FontWeight.w800 : FontWeight.w500,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
