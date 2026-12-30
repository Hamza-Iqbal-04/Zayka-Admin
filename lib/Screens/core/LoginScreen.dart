// lib/Screens/core/LoginScreen.dart
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../Widgets/Authorization.dart';
import '../../Widgets/pos_touch_keyboard.dart';
import '../../constants.dart';
import '../../providers/kiosk_mode_provider.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/security_utils.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    this.initialPinMode = true,
    this.sessionNotice,
  });

  /// Defaults to the touch-friendly 4-6 digit PIN pad on POS terminals.
  final bool initialPinMode;

  /// Optional operating-day or security notice explaining why re-login is needed.
  final String? sessionNotice;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _pinController = TextEditingController();
  final TouchKeyboardController _touchKeyboard = TouchKeyboardController();

  late bool _isPinMode;
  bool _isLoading = false;
  bool _isResettingPassword = false;
  bool _isPasswordVisible = false;
  bool _isPinVisible = false;
  String? _errorMessage;

  // --- RATE LIMITING STATE ---
  int _failedAttempts = 0;
  DateTime? _lockoutEndTime;
  static const String _lockoutEndKey = 'login_lockout_end';
  static const String _failedAttemptsKey = 'login_failed_attempts';

  @override
  void initState() {
    super.initState();
    _isPinMode = widget.initialPinMode;
    _loadRateLimitState();
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _pinController.dispose();
    _touchKeyboard.dispose();
    super.dispose();
  }

  Future<void> _loadRateLimitState() async {
    final prefs = await SharedPreferences.getInstance();
    final lockoutEndMs = prefs.getInt(_lockoutEndKey);
    final attempts = prefs.getInt(_failedAttemptsKey) ?? 0;
    if (!mounted) return;

    setState(() {
      _failedAttempts = attempts;
      if (lockoutEndMs != null) {
        _lockoutEndTime = DateTime.fromMillisecondsSinceEpoch(lockoutEndMs);
        if (_lockoutEndTime!.isBefore(DateTime.now())) {
          _lockoutEndTime = null;
          _failedAttempts = 0;
          Future.microtask(_clearRateLimitState);
        }
      }
    });
  }

  Future<void> _saveRateLimitState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_failedAttemptsKey, _failedAttempts);
    if (_lockoutEndTime != null) {
      await prefs.setInt(
        _lockoutEndKey,
        _lockoutEndTime!.millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _clearRateLimitState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lockoutEndKey);
    await prefs.remove(_failedAttemptsKey);
  }

  bool get _isLockedOut {
    if (_lockoutEndTime == null) return false;
    return _lockoutEndTime!.isAfter(DateTime.now());
  }

  String get _lockoutRemainingTime {
    if (_lockoutEndTime == null) return '';
    final remaining = _lockoutEndTime!.difference(DateTime.now());
    if (remaining.isNegative) return '';
    final minutes = remaining.inMinutes;
    final seconds = remaining.inSeconds % 60;
    return '${minutes}m ${seconds}s';
  }

  void _switchAuthMode(bool usePinMode) {
    if (_isPinMode == usePinMode || _isLoading || _isResettingPassword) return;
    _touchKeyboard.hide();
    setState(() {
      _isPinMode = usePinMode;
      _errorMessage = null;
    });
  }

  Future<void> _loginWithPin() async {
    if (_isLoading || _isResettingPassword) return;
    if (_isLockedOut) {
      setState(
        () => _errorMessage =
            'Too many failed attempts. Please try again in $_lockoutRemainingTime',
      );
      return;
    }

    final pin = _pinController.text.trim();
    if (!RegExp(r'^\d{4,6}$').hasMatch(pin)) {
      setState(() => _errorMessage = 'Enter your 4 to 6 digit Staff PIN.');
      return;
    }

    // Trigger OS browser fullscreen synchronously inside the user tap gesture
    // before awaiting Cloud Function auth so the browser honors fullscreen immediately.
    final kioskMode = context.read<KioskModeProvider>();
    if (kioskMode.isBrowserFullscreenSupported && !kioskMode.isBrowserFullscreen) {
      unawaited(kioskMode.enterBrowserFullscreen());
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final authService = context.read<AuthService>();
      final error = await authService.signInWithPosPin(pin);
      if (error != null && mounted) {
        // Only penalize failed-attempt lockout for wrong/invalid PIN credentials,
        // never for transient network, server, or IAM configuration errors.
        if (authService.lastPinErrorIsCredentialFailure) {
          _failedAttempts++;
          if (_failedAttempts >= AppConstants.maxLoginAttempts) {
            _lockoutEndTime = DateTime.now().add(
              AppConstants.loginLockoutDuration,
            );
            await _saveRateLimitState();
            if (!mounted) return;
            setState(
              () => _errorMessage =
                  'Too many failed attempts. Locked for ${AppConstants.loginLockoutDuration.inMinutes} minutes.',
            );
          } else {
            await _saveRateLimitState();
            if (!mounted) return;
            setState(() {
              _errorMessage = error;
              _pinController.clear();
            });
          }
        } else {
          setState(() => _errorMessage = error);
        }
      } else if (error == null) {
        await _clearRateLimitState();
        if (mounted) {
          _touchKeyboard.hide();
          FocusScope.of(context).unfocus();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = 'PIN sign-in failed. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _login() async {
    if (_isLoading || _isResettingPassword) return;
    if (_isLockedOut) {
      setState(
        () => _errorMessage =
            'Too many failed attempts. Please try again in $_lockoutRemainingTime',
      );
      return;
    }

    if (!_formKey.currentState!.validate()) return;
    _touchKeyboard.hide();
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final authService = context.read<AuthService>();
      final email = _emailController.text.trim().toLowerCase();
      final error = await authService.signInWithEmailAndPassword(
        email,
        _passwordController.text.trim(),
      );

      if (error != null && mounted) {
        _failedAttempts++;
        if (_failedAttempts >= AppConstants.maxLoginAttempts) {
          _lockoutEndTime = DateTime.now().add(
            AppConstants.loginLockoutDuration,
          );
          await _saveRateLimitState();
          if (!mounted) return;
          setState(
            () => _errorMessage =
                'Too many failed attempts. Account locked for ${AppConstants.loginLockoutDuration.inMinutes} minutes.',
          );
        } else {
          await _saveRateLimitState();
          if (!mounted) return;
          final remaining = AppConstants.maxLoginAttempts - _failedAttempts;
          setState(
            () => _errorMessage = '$error ($remaining attempts remaining)',
          );
        }
      } else if (error == null) {
        await _clearRateLimitState();
        if (mounted) {
          FocusScope.of(context).unfocus();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _errorMessage = 'An unexpected error occurred.');
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _resetPassword() async {
    if (_isLoading || _isResettingPassword) return;
    final email = _emailController.text.trim().toLowerCase();

    final emailError = InputValidator.validateEmail(email);
    if (emailError != null) {
      setState(() => _errorMessage = emailError);
      return;
    }

    setState(() {
      _isResettingPassword = true;
      _errorMessage = null;
    });

    try {
      await FirebaseAuth.instance
          .sendPasswordResetEmail(email: email)
          .timeout(const Duration(seconds: 20));

      if (mounted) {
        final colors = context.appColors;
        setState(() => _isResettingPassword = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.check_circle, color: colors.onPrimary, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Password reset link sent to $email',
                    style: TextStyle(color: colors.onPrimary),
                  ),
                ),
              ],
            ),
            backgroundColor: colors.success,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (mounted) {
        setState(() {
          _isResettingPassword = false;
          if (e.code == 'user-not-found') {
            _errorMessage = 'No account found with this email address.';
          } else if (e.code == 'invalid-email') {
            _errorMessage = 'Please enter a valid email address.';
          } else if (e.code == 'network-request-failed') {
            _errorMessage =
                'Network error. Please check your connection and try again.';
          } else if (e.code == 'too-many-requests') {
            _errorMessage =
                'Too many reset attempts. Please wait a few minutes and try again.';
          } else {
            _errorMessage = 'Failed to send reset email. Please try again.';
          }
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _isResettingPassword = false;
          _errorMessage =
              'Password reset timed out. Please check your internet connection and try again.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isResettingPassword = false;
          _errorMessage = 'An unexpected error occurred. Please try again.';
        });
      }
    }
  }

  Future<void> _contactSupport() async {
    if (_isLoading) return;
    final Uri emailLaunchUri = Uri(
      scheme: 'mailto',
      path: 'info@ingridtech.net',
      query: 'subject=Login Issue - Admin App',
    );
    if (await canLaunchUrl(emailLaunchUri)) {
      await launchUrl(emailLaunchUri);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final viewportHeight = MediaQuery.sizeOf(context).height;
    final bool compactHeight = viewportHeight < 790;

    return Scaffold(
      backgroundColor: colors.pageBackground,
      body: TouchKeyboardHost(
        controller: _touchKeyboard,
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: 24.0,
              vertical: compactHeight ? 14 : 24,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Container(
                padding: EdgeInsets.all(compactHeight ? 22 : 28),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: colors.border),
                  boxShadow: colors.panelShadow(blur: 28, y: 16),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // --- BRANDING ---
                    Center(
                      child: Container(
                        height: compactHeight ? 82 : 104,
                        width: compactHeight ? 82 : 104,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: colors.surfaceRaised,
                          border: Border.all(color: colors.border),
                          boxShadow: colors.panelShadow(blur: 18, y: 8),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12.0),
                          child: Image.asset(
                            'assets/chowking.webp',
                            fit: BoxFit.contain,
                            errorBuilder: (context, error, stackTrace) => Icon(
                              Icons.restaurant_menu_rounded,
                              size: 46,
                              color: colors.primary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: compactHeight ? 12 : 18),

                    Text(
                      'Welcome Back',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: colors.textPrimary,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _isPinMode
                          ? 'Enter your 4-6 digit Staff PIN'
                          : 'Sign in to manage your branch',
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: colors.textSecondary),
                    ),
                    SizedBox(height: compactHeight ? 14 : 20),

                    // --- LOGIN MODE SWITCHER ---
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: colors.surfaceSubtle,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: colors.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _ModeTabButton(
                              label: 'PIN Login',
                              icon: Icons.pin_rounded,
                              selected: _isPinMode,
                              onTap: () => _switchAuthMode(true),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: _ModeTabButton(
                              label: 'Email & Password',
                              icon: Icons.email_outlined,
                              selected: !_isPinMode,
                              onTap: () => _switchAuthMode(false),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: compactHeight ? 14 : 20),

                    if (widget.sessionNotice != null &&
                        widget.sessionNotice!.trim().isNotEmpty)
                      Container(
                        padding: const EdgeInsets.all(12),
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: colors.warning.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: colors.warning.withValues(alpha: 0.30),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.schedule_rounded,
                              color: colors.warning,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                widget.sessionNotice!,
                                style: TextStyle(
                                  color: colors.textPrimary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    if (_errorMessage != null)
                      Container(
                        padding: const EdgeInsets.all(12),
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: colors.danger.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: colors.danger.withValues(alpha: 0.24),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              color: colors.danger,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    if (_isPinMode)
                      _buildPinLoginSection(colors, compactHeight)
                    else
                      _buildEmailLoginSection(colors),

                    SizedBox(height: compactHeight ? 14 : 24),

                    // --- FOOTER ---
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Trouble logging in? ',
                          style: TextStyle(color: colors.textSecondary),
                        ),
                        GestureDetector(
                          onTap: _contactSupport,
                          child: Text(
                            'Contact Support',
                            style: TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPinLoginSection(AppThemeColors colors, bool compactHeight) {
    final pinLength = _pinController.text.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // PIN dots + hardware-keyboard-friendly field
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colors.surfaceRaised,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.borderStrong),
          ),
          child: Row(
            children: [
              Icon(Icons.lock_clock_outlined, color: colors.primary, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: _isPinVisible
                    ? TextField(
                        controller: _pinController,
                        enabled: !_isLoading,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 22,
                          letterSpacing: 8,
                          fontWeight: FontWeight.w800,
                          color: colors.textPrimary,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(6),
                        ],
                        onChanged: (_) => setState(() => _errorMessage = null),
                        onSubmitted: (_) => _loginWithPin(),
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                          hintText: '• • • •',
                          hintStyle: TextStyle(color: colors.textMuted),
                        ),
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(6, (idx) {
                          final filled = idx < pinLength;
                          return Container(
                            width: 14,
                            height: 14,
                            margin: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: filled
                                  ? colors.primary
                                  : colors.surfaceSubtle,
                              border: Border.all(
                                color:
                                    filled ? colors.primary : colors.borderStrong,
                              ),
                            ),
                          );
                        }),
                      ),
              ),
              IconButton(
                tooltip: _isPinVisible ? 'Hide PIN' : 'Show PIN',
                onPressed: () => setState(() => _isPinVisible = !_isPinVisible),
                icon: Icon(
                  _isPinVisible ? Icons.visibility_off : Icons.visibility,
                  color: colors.textMuted,
                  size: 20,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        IgnorePointer(
          ignoring: _isLoading,
          child: Opacity(
            opacity: _isLoading ? 0.55 : 1.0,
            child: PosTouchNumpad(
              controller: _pinController,
              allowDecimal: false,
              maxLength: 6,
              replaceDefaultZero: false,
              hideDotInIntMode: true,
              compact: compactHeight,
              onChanged: (_) => setState(() => _errorMessage = null),
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: compactHeight ? 46 : 52,
          child: ElevatedButton(
            key: const ValueKey('pin-login-submit-btn'),
            onPressed: _isLoading ? null : _loginWithPin,
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
              disabledBackgroundColor: colors.primary.withValues(alpha: 0.72),
              disabledForegroundColor: colors.onPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: _isLoading ? 0 : 2,
            ),
            child: _isLoading
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          color: colors.onPrimary,
                          strokeWidth: 2.2,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Signing in...',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: colors.onPrimary,
                        ),
                      ),
                    ],
                  )
                : Text(
                    'Sign In',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: colors.onPrimary,
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmailLoginSection(AppThemeColors colors) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Builder(
            builder: (fieldContext) => TextFormField(
              controller: _emailController,
              enabled: !_isLoading && !_isResettingPassword,
              style: TextStyle(color: colors.textPrimary),
              decoration: _buildInputDecoration(
                'Work Email',
                Icons.email_outlined,
              ).copyWith(
                suffixIcon: TouchKeyboardSuffixButton(
                  textController: _emailController,
                  label: 'Work Email',
                ),
              ),
              keyboardType: TextInputType.emailAddress,
              textInputAction: TextInputAction.next,
              onTap: () {
                TouchKeyboardScope.openFor(
                  fieldContext,
                  _emailController,
                  label: 'Work Email',
                );
              },
              validator: (value) => InputValidator.validateEmail(value),
            ),
          ),
          const SizedBox(height: 16),
          Builder(
            builder: (fieldContext) => TextFormField(
              controller: _passwordController,
              enabled: !_isLoading && !_isResettingPassword,
              style: TextStyle(color: colors.textPrimary),
              obscureText: !_isPasswordVisible,
              decoration: _buildInputDecoration(
                'Password',
                Icons.lock_outline,
              ).copyWith(
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TouchKeyboardSuffixButton(
                      textController: _passwordController,
                      label: 'Password',
                      onSubmitted: _login,
                    ),
                    IconButton(
                      icon: Icon(
                        _isPasswordVisible
                            ? Icons.visibility
                            : Icons.visibility_off,
                        color: colors.textMuted,
                      ),
                      onPressed: () => setState(
                        () => _isPasswordVisible = !_isPasswordVisible,
                      ),
                    ),
                  ],
                ),
              ),
              onTap: () {
                TouchKeyboardScope.openFor(
                  fieldContext,
                  _passwordController,
                  label: 'Password',
                  onSubmitted: _login,
                );
              },
              onFieldSubmitted: (_) => _login(),
              validator: (value) =>
                  (value == null || value.isEmpty) ? 'Password is required' : null,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed:
                  (_isLoading || _isResettingPassword) ? null : _resetPassword,
              child: _isResettingPassword
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      'Forgot Password?',
                      style: TextStyle(color: colors.primary),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 50,
            child: ElevatedButton(
              onPressed: (_isLoading || _isResettingPassword) ? null : _login,
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                disabledBackgroundColor: colors.surfaceSubtle,
                disabledForegroundColor: colors.textMuted,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 2,
              ),
              child: _isLoading
                  ? SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        color: colors.onPrimary,
                        strokeWidth: 2,
                      ),
                    )
                  : Text(
                      'Login',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: colors.onPrimary,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  InputDecoration _buildInputDecoration(String label, IconData icon) {
    final colors = context.appColors;

    return InputDecoration(
      labelText: label,
      labelStyle: TextStyle(color: colors.textSecondary),
      prefixIcon: Icon(icon, color: colors.textMuted),
      filled: true,
      fillColor: colors.surfaceRaised,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.primary, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: colors.danger, width: 2),
      ),
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ModeTabButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Material(
      color: selected ? colors.surface : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: selected ? Border.all(color: colors.border) : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? colors.primary : colors.textMuted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? colors.textPrimary : colors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
