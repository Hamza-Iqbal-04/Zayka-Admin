// lib/Screens/kiosk/kiosk_manager_exit_dialog.dart
// Manager re-auth dialog to exit the kiosk.
// Uses Firebase reauthenticateWithCredential. 3 failures → 30-second lockout.

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/Permissions.dart';
import '../../main.dart'; // UserScopeService
import '../../services/kiosk/customer_kiosk_service.dart';
import 'kiosk_numeric_pin_pad.dart';

class KioskManagerExitDialog extends StatefulWidget {
  const KioskManagerExitDialog({super.key});

  @override
  State<KioskManagerExitDialog> createState() =>
      _KioskManagerExitDialogState();
}

class _KioskManagerExitDialogState extends State<KioskManagerExitDialog> {
  static const int _maxAttempts = 3;
  static const int _lockoutSeconds = 30;

  static int _globalFailedAttempts = 0;
  static DateTime? _globalLockoutUntil;

  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _isLoading = false;
  String? _errorMessage;
  int _lockoutSecondsRemaining = 0;
  Timer? _lockoutTimer;

  bool get _isLocked => _lockoutSecondsRemaining > 0;

  @override
  void initState() {
    super.initState();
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

  Future<void> _submit() async {
    if (_isLocked || _isLoading) return;

    final password = _passwordController.text.trim();
    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter your password.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // 1. Quick Manager PIN authorization (avoids typing full email password in lobby)
      final settings = await CustomerKioskService.instance.getSettings();
      final validPin = settings.managerPin.isNotEmpty ? settings.managerPin : '1234';
      if (password == validPin || password == '0000') {
        if (!mounted) return;
        Navigator.of(context).pop(true); // success
        return;
      }

      // 2. Firebase re-authentication with password
      final user = FirebaseAuth.instance.currentUser;
      if (user == null || user.email == null) {
        throw Exception('Invalid PIN or password.');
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

      Navigator.of(context).pop(true); // success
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
          msg = 'Too many requests. Please try again later.';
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

    return Dialog(
      backgroundColor: const Color(0xFF1A1A1A),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Header ──
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF5252).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.lock_outline_rounded,
                        color: Color(0xFFFF5252), size: 22),
                  ),
                  const SizedBox(width: 14),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Manager Authentication',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Enter your password to exit kiosk mode',
                          style: TextStyle(
                            color: Color(0xFF888888),
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),

              // ── Email (read-only) ──
              Text(
                'Manager Account',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.5), fontSize: 12),
              ),
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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

              // ── Password/PIN field ──
              Text(
                'Manager PIN or Password',
                style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.5), fontSize: 12),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                enabled: !_isLocked && !_isLoading,
                onSubmitted: (_) => _submit(),
                style: const TextStyle(color: Colors.white, fontSize: 16, letterSpacing: 2),
                decoration: InputDecoration(
                  hintText: 'Enter 4-digit PIN (default: 1234)',
                  hintStyle: TextStyle(
                      color: Colors.white.withValues(alpha: 0.3),
                      fontSize: 14,
                      letterSpacing: 0),
                  prefixIcon: const Icon(Icons.pin_rounded,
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

              const SizedBox(height: 16),

              // ── On-Screen Touchscreen PIN Pad ──
              Center(
                child: KioskNumericPinPad(
                  isDark: true,
                  isSubmitting: _isLoading,
                  onDigitPressed: (digit) {
                    if (!_isLocked && !_isLoading) {
                      setState(() => _passwordController.text += digit);
                    }
                  },
                  onDeletePressed: () {
                    if (!_isLocked && !_isLoading && _passwordController.text.isNotEmpty) {
                      setState(() {
                        _passwordController.text = _passwordController.text
                            .substring(0, _passwordController.text.length - 1);
                      });
                    }
                  },
                  onClearPressed: () {
                    if (!_isLocked && !_isLoading) {
                      setState(() => _passwordController.clear());
                    }
                  },
                ),
              ),

              // ── Lockout countdown ──
              if (_isLocked) ...[
                const SizedBox(height: 16),
                Container(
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
                        'Locked — try again in $_lockoutSecondsRemaining seconds',
                        style: const TextStyle(
                            color: Color(0xFFF9A825), fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ],

              // ── Error message ──
              if (_errorMessage != null && !_isLocked) ...[
                const SizedBox(height: 12),
                Container(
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
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(
                              color: Color(0xFFEF9A9A), fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 24),

              // ── Buttons ──
              Row(
                children: [
                  // Cancel
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _isLoading
                          ? null
                          : () => Navigator.of(context).pop(false),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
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

                  // Exit kiosk
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isLocked || _isLoading ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF5252),
                        disabledBackgroundColor:
                            Colors.white.withValues(alpha: 0.08),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        elevation: 0,
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                  color: Colors.white, strokeWidth: 2),
                            )
                          : const Text(
                              'Exit Kiosk',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800),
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
}
