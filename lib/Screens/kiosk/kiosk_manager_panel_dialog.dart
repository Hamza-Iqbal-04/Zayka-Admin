// lib/Screens/kiosk/kiosk_manager_panel_dialog.dart
// On-site Manager Kiosk Control Panel:
// PIN authenticated: toggle Out-of-Service, test printer, refresh menu, exit kiosk mode.

import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../Widgets/Permissions.dart';
import '../../main.dart'; // UserScopeService
import '../../providers/customer_kiosk_provider.dart';
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../services/kiosk/kiosk_image_cache_manager.dart';
import 'kiosk_numeric_pin_pad.dart';

class KioskManagerPanelDialog extends StatefulWidget {
  const KioskManagerPanelDialog({super.key});

  static Future<bool?> show(BuildContext context) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const KioskManagerPanelDialog(),
    );
  }

  @override
  State<KioskManagerPanelDialog> createState() =>
      _KioskManagerPanelDialogState();
}

class _KioskManagerPanelDialogState extends State<KioskManagerPanelDialog> {
  final TextEditingController _passwordController = TextEditingController();
  bool _isAuthenticated = false;
  bool _isLoading = false;
  String? _errorMessage;
  int _failedAttempts = 0;
  DateTime? _lockoutUntil;
  Timer? _lockoutTimer;
  int _lockoutSecondsRemaining = 0;

  @override
  void dispose() {
    _passwordController.dispose();
    _lockoutTimer?.cancel();
    super.dispose();
  }

  Future<void> _authenticate() async {
    if (_lockoutSecondsRemaining > 0 || _isLoading) return;
    final password = _passwordController.text.trim();
    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter password.');
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // 1. Server-verified Manager Exit PIN check (salted scrypt hash, rate-limited)
      final kiosk = context.read<CustomerKioskProvider>();
      final pinCheck = await CustomerKioskService.instance.verifyManagerPin(
        pin: password,
        branchId: kiosk.activeBranchId,
      );
      if (pinCheck['valid'] == true) {
        if (!mounted) return;
        setState(() {
          _isAuthenticated = true;
          _isLoading = false;
        });
        return;
      }
      if (pinCheck['reason'] == 'locked') {
        final wait = (pinCheck['waitSeconds'] as num?)?.toInt() ?? 120;
        throw Exception('Too many failed attempts. Try again in ${wait}s.');
      }

      // 2. Fallback: Firebase re-authentication with manager password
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
        throw Exception('Access denied: Manager permissions required.');
      }

      setState(() {
        _isAuthenticated = true;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      _failedAttempts++;
      if (_failedAttempts >= 3) {
        _lockoutUntil = DateTime.now().add(const Duration(seconds: 30));
        _startLockoutTimer();
      }
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString().replaceAll('Exception:', '').trim();
      });
    }
  }

  void _startLockoutTimer() {
    _lockoutTimer?.cancel();
    _lockoutTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final remaining = _lockoutUntil?.difference(DateTime.now()).inSeconds ?? 0;
      if (remaining <= 0) {
        t.cancel();
        setState(() {
          _failedAttempts = 0;
          _lockoutSecondsRemaining = 0;
          _lockoutUntil = null;
        });
      } else {
        setState(() => _lockoutSecondsRemaining = remaining);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.35),
                blurRadius: 36,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: _isAuthenticated
                ? _buildManagerControlsView()
                : _buildManagerLoginView(),
          ),
        ),
      ),
    );
  }

  // ── Step 1: PIN/Password Authorization ─────────────────────────────────────

  Widget _buildManagerLoginView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          color: const Color(0xFF1E1E1E),
          child: Row(
            children: [
              const Icon(Icons.admin_panel_settings_rounded,
                  color: Color(0xFFFFBC0D), size: 28),
              const SizedBox(width: 14),
              const Expanded(
                child: Text(
                  'Kiosk Manager Control',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(false),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            children: [
              const Text(
                'Enter manager password to access kiosk configuration & maintenance controls.',
                style: TextStyle(color: Color(0xFF4B5563), fontSize: 15),
              ),
              const SizedBox(height: 20),

              // Password input
              TextField(
                controller: _passwordController,
                obscureText: true,
                enabled: _lockoutSecondsRemaining == 0,
                style: const TextStyle(fontSize: 16, letterSpacing: 2),
                decoration: InputDecoration(
                  labelText: 'Manager PIN or Password',
                  hintText: 'Enter manager PIN or account password',
                  prefixIcon: const Icon(Icons.pin_rounded),
                  filled: true,
                  fillColor: const Color(0xFFF9FAFB),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                  ),
                ),
                onSubmitted: (_) => _authenticate(),
              ),

              const SizedBox(height: 16),

              // ── Touchscreen Numeric Keypad ──
              Center(
                child: KioskNumericPinPad(
                  isDark: false,
                  isSubmitting: _isLoading,
                  onDigitPressed: (digit) {
                    if (_lockoutSecondsRemaining == 0 && !_isLoading) {
                      setState(() => _passwordController.text += digit);
                    }
                  },
                  onDeletePressed: () {
                    if (_lockoutSecondsRemaining == 0 &&
                        !_isLoading &&
                        _passwordController.text.isNotEmpty) {
                      setState(() {
                        _passwordController.text = _passwordController.text
                            .substring(0, _passwordController.text.length - 1);
                      });
                    }
                  },
                  onClearPressed: () {
                    if (_lockoutSecondsRemaining == 0 && !_isLoading) {
                      setState(() => _passwordController.clear());
                    }
                  },
                ),
              ),

              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: const TextStyle(
                      color: Color(0xFFDC2626),
                      fontSize: 13,
                      fontWeight: FontWeight.w600),
                ),
              ],

              if (_lockoutSecondsRemaining > 0) ...[
                const SizedBox(height: 12),
                Text(
                  'Too many failed attempts. Locked for $_lockoutSecondsRemaining seconds.',
                  style: const TextStyle(
                      color: Color(0xFFDC2626),
                      fontSize: 13,
                      fontWeight: FontWeight.w700),
                ),
              ],

              const SizedBox(height: 24),

              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton(
                  onPressed: _lockoutSecondsRemaining > 0 || _isLoading
                      ? null
                      : _authenticate,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFFBC0D),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  child: _isLoading
                      ? const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.5, color: Color(0xFF121212)),
                        )
                      : const Text(
                          'UNLOCK CONTROLS',
                          style: TextStyle(
                            color: Color(0xFF121212),
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Step 2: Full Manager Controls (Service toggle, Cache, Exit) ─────────────

  Widget _buildManagerControlsView() {
    final kiosk = context.watch<CustomerKioskProvider>();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          color: const Color(0xFF1E1E1E),
          child: Row(
            children: [
              const Icon(Icons.manage_accounts_rounded,
                  color: Color(0xFFFFBC0D), size: 28),
              const SizedBox(width: 14),
              const Expanded(
                child: Text(
                  'Kiosk Operations Console',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(false),
                icon: const Icon(Icons.close_rounded, color: Colors.white),
              ),
            ],
          ),
        ),

        Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            children: [
              // Service Status Toggle
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: kiosk.isOutOfService
                      ? const Color(0xFFFEE2E2)
                      : const Color(0xFFDCFCE7),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: kiosk.isOutOfService
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF22C55E),
                    width: 2,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      kiosk.isOutOfService
                          ? Icons.pause_circle_filled_rounded
                          : Icons.check_circle_rounded,
                      color: kiosk.isOutOfService
                          ? const Color(0xFFDC2626)
                          : const Color(0xFF16A34A),
                      size: 32,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            kiosk.isOutOfService
                                ? 'KIOSK IS OUT OF SERVICE'
                                : 'KIOSK IS ACTIVE & ACCEPTING ORDERS',
                            style: TextStyle(
                              color: kiosk.isOutOfService
                                  ? const Color(0xFF991B1B)
                                  : const Color(0xFF166534),
                              fontSize: 14,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            kiosk.isOutOfService
                                ? 'Self-checkout is paused for customers'
                                : 'Operational and open for customer ordering',
                            style: TextStyle(
                              color: kiosk.isOutOfService
                                  ? const Color(0xFFB91C1C)
                                  : const Color(0xFF15803D),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: !kiosk.isOutOfService,
                      activeColor: const Color(0xFF16A34A),
                      onChanged: (val) async {
                        final outOfService = !val;
                        final sm = ScaffoldMessenger.of(context);
                        try {
                          await CustomerKioskService.instance
                              .updateKioskServiceStatus(
                            isOutOfService: outOfService,
                            reason: outOfService
                                ? 'Kiosk paused for maintenance / cleaning'
                                : null,
                            branchId: kiosk.activeBranchId,
                          );
                          kiosk.setOutOfService(outOfService);
                        } catch (e) {
                          sm.showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Could not update kiosk service status. Please check permissions.',
                              ),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      },
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 24),

              // Diagnostics & Refresh Actions
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final sm = ScaffoldMessenger.of(context);
                        await KioskImageCacheManager.instance.emptyCache();
                        sm.showSnackBar(
                          const SnackBar(content: Text('Menu cache cleared successfully')),
                        );
                      },
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Reload Menu Cache'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text(
                              'Configure a silent receipt printer in Admin → Printer Settings to enable kiosk auto-printing.',
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.print_rounded),
                      label: const Text('Printer Status'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 20),

              // Emergency Exit Kiosk Mode
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton.icon(
                  onPressed: () {
                    Navigator.of(context).pop(true); // Confirmed exit
                  },
                  icon: const Icon(Icons.exit_to_app_rounded, color: Colors.white),
                  label: const Text(
                    'EXIT TO POS DESKTOP',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFDA291C), // McDonald's Red
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
