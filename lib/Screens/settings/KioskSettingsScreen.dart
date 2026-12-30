// lib/Screens/settings/KioskSettingsScreen.dart
// Enterprise Kiosk Configuration & Device Telemetry Fleet Management.

import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../constants.dart';
import '../../main.dart'; // UserScopeService
import '../../services/kiosk/customer_kiosk_service.dart';
import '../../theme/app_theme_tokens.dart';

class KioskSettingsScreen extends StatefulWidget {
  const KioskSettingsScreen({super.key});

  @override
  State<KioskSettingsScreen> createState() => _KioskSettingsScreenState();
}

class _KioskSettingsScreenState extends State<KioskSettingsScreen> {
  String _selectedBranchId = ''; // empty string = Global default
  bool _isLoading = true;
  bool _isSaving = false;
  String? _loadError;

  // Form Controllers
  final TextEditingController _welcomeTitleCtrl = TextEditingController();
  final TextEditingController _welcomeTitleArCtrl = TextEditingController();
  final TextEditingController _welcomeSubtitleCtrl = TextEditingController();
  final TextEditingController _welcomeSubtitleArCtrl = TextEditingController();
  final TextEditingController _outOfServiceMsgCtrl = TextEditingController();
  final TextEditingController _outOfServiceMsgArCtrl = TextEditingController();
  final TextEditingController _timeoutCtrl = TextEditingController();
  final TextEditingController _warningCtrl = TextEditingController();
  final TextEditingController _taxPercentCtrl = TextEditingController();
  final TextEditingController _managerPinCtrl = TextEditingController();

  bool _kioskEnabled = true;
  bool _isOutOfService = false;
  bool _enablePayHere = false;
  bool _enablePayAtCounter = true;
  bool _requireTableNumber = true;
  bool _allowAccessibility = true;
  bool _allowTakeaway = true;
  bool _allowDineIn = true;
  bool _obscurePin = true;

  KioskSettings _loadedSettings = const KioskSettings();
  StreamSubscription<KioskSettings>? _settingsSub;

  bool _isSuperAdminScope = false;
  List<String> _assignedBranchIds = const [];

  @override
  void initState() {
    super.initState();
    try {
      final scope = context.read<UserScopeService>();
      _isSuperAdminScope = scope.isSuperAdmin || scope.isDevAdmin;
      _assignedBranchIds = scope.branchIds;
      if (!_isSuperAdminScope && _assignedBranchIds.isNotEmpty) {
        _selectedBranchId = _assignedBranchIds.first;
      }
    } catch (_) {}
    _loadSettingsForBranch(_selectedBranchId);
  }

  @override
  void dispose() {
    _settingsSub?.cancel();
    _welcomeTitleCtrl.dispose();
    _welcomeTitleArCtrl.dispose();
    _welcomeSubtitleCtrl.dispose();
    _welcomeSubtitleArCtrl.dispose();
    _outOfServiceMsgCtrl.dispose();
    _outOfServiceMsgArCtrl.dispose();
    _timeoutCtrl.dispose();
    _warningCtrl.dispose();
    _taxPercentCtrl.dispose();
    _managerPinCtrl.dispose();
    super.dispose();
  }

  void _loadSettingsForBranch(String branchId) {
    _settingsSub?.cancel();
    setState(() {
      _isLoading = true;
      _loadError = null;
    });

    _settingsSub = CustomerKioskService.instance
        .watchSettings(branchId: branchId.isEmpty ? null : branchId)
        .listen(
      (s) {
        if (!mounted) return;
        setState(() {
          _loadedSettings = s;
          _kioskEnabled = s.kioskEnabled;
          _isOutOfService = s.isOutOfService;
          _welcomeTitleCtrl.text = s.welcomeTitle;
          _welcomeTitleArCtrl.text = s.welcomeTitleAr;
          _welcomeSubtitleCtrl.text = s.welcomeSubtitle;
          _welcomeSubtitleArCtrl.text = s.welcomeSubtitleAr;
          _outOfServiceMsgCtrl.text = s.outOfServiceMessage;
          _outOfServiceMsgArCtrl.text = s.outOfServiceMessageAr;
          _timeoutCtrl.text = s.inactivityTimeoutSeconds.toString();
          _warningCtrl.text = s.inactivityWarningSeconds.toString();
          _taxPercentCtrl.text = s.taxPercent.toString();
          _managerPinCtrl.text = '';
          _enablePayHere = s.enablePayHere;
          _enablePayAtCounter = s.enablePayAtCounter;
          _requireTableNumber = s.requireTableNumberForDineIn;
          _allowAccessibility = s.allowAccessibilityMode;
          _allowTakeaway = s.supportsTakeaway;
          _allowDineIn = s.supportsDineIn;
          _loadError = null;
          _isLoading = false;
        });
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _loadError = error.toString();
          _isLoading = false;
        });
      },
    );
  }

  Future<void> _save() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);

    try {
      final allowedTypes = <String>[];
      if (_allowTakeaway) allowedTypes.add('takeaway');
      if (_allowDineIn) allowedTypes.add('dine_in');
      if (allowedTypes.isEmpty) allowedTypes.add('takeaway');

      // Preserve currency, logoUrl, upsellProductIds via copyWith!
      final settings = _loadedSettings.copyWith(
        kioskEnabled: _kioskEnabled,
        isOutOfService: _isOutOfService,
        welcomeTitle: _welcomeTitleCtrl.text.trim(),
        welcomeTitleAr: _welcomeTitleArCtrl.text.trim(),
        welcomeSubtitle: _welcomeSubtitleCtrl.text.trim(),
        welcomeSubtitleAr: _welcomeSubtitleArCtrl.text.trim(),
        outOfServiceMessage: _outOfServiceMsgCtrl.text.trim(),
        outOfServiceMessageAr: _outOfServiceMsgArCtrl.text.trim(),
        inactivityTimeoutSeconds: int.tryParse(_timeoutCtrl.text.trim()) ?? 60,
        inactivityWarningSeconds: int.tryParse(_warningCtrl.text.trim()) ?? 15,
        taxPercent: double.tryParse(_taxPercentCtrl.text.trim()) ?? 0.0,
        allowedOrderTypes: allowedTypes,
        enablePayHere: _enablePayHere,
        enablePayAtCounter: _enablePayAtCounter,
        requireTableNumberForDineIn: _requireTableNumber,
        allowAccessibilityMode: _allowAccessibility,
      );

      final branchScope = _selectedBranchId.isEmpty ? null : _selectedBranchId;
      await CustomerKioskService.instance.saveSettings(
        settings,
        branchId: branchScope,
      );

      // Update Manager Exit PIN securely on server only if a new PIN was entered
      final newPin = _managerPinCtrl.text.trim();
      if (newPin.isNotEmpty) {
        await CustomerKioskService.instance.setManagerPin(
          pin: newPin,
          branchId: branchScope,
        );
        _managerPinCtrl.clear();
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle_rounded, color: Color(0xFFFFBC0D)),
              const SizedBox(width: 12),
              Text(
                _selectedBranchId.isEmpty
                    ? 'Global kiosk configuration saved successfully.'
                    : 'Branch kiosk configuration saved successfully.',
              ),
            ],
          ),
          backgroundColor: const Color(0xFF1E1E1E),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not save kiosk settings: $e'),
          backgroundColor: const Color(0xFFDC2626),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.cloud_off_rounded,
                            size: 40, color: Color(0xFFDC2626)),
                        const SizedBox(height: 12),
                        Text(
                          'Could not load kiosk settings from Firebase:\n$_loadError',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton.icon(
                          onPressed: () =>
                              _loadSettingsForBranch(_selectedBranchId),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              : SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Branch Scope Selector Bar ──
                  _buildBranchSelectorBar(colors, isDark),
                  const SizedBox(height: 16),
                  _buildStandaloneKioskUrlCard(isDark),
                  const SizedBox(height: 24),

                  // ── Row of Configuration Cards ──
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Left Column: Availability, Timers & Ordering
                      Expanded(
                        child: Column(
                          children: [
                            _buildAvailabilityCard(colors, isDark),
                            const SizedBox(height: 20),
                            _buildOrderingAndPaymentCard(colors, isDark),
                            const SizedBox(height: 20),
                            _buildSecurityCard(colors, isDark),
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),

                      // Right Column: Localization, Branding & Device Telemetry
                      Expanded(
                        child: Column(
                          children: [
                            _buildLocalizationCard(colors, isDark),
                            const SizedBox(height: 20),
                            _buildTelemetryFleetCard(colors, isDark),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),

                  // ── Sticky Save Action Bar ──
                  _buildSaveButton(colors),
                ],
              ),
            ),
    );
  }

  String _standaloneKioskUrl() {
    final host = Uri.base.host.trim().toLowerCase();
    final String base;
    if (host.isEmpty ||
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host == 'qa-chowking.web.app' ||
        host == 'qa-chowking.firebaseapp.com') {
      base = 'https://chowking-kiosk.web.app';
    } else if (host.startsWith('kiosk-') ||
        host.startsWith('kiosk.') ||
        host.endsWith('-kiosk.web.app')) {
      base = '${Uri.base.scheme}://$host';
    } else if (host.endsWith('.web.app') || host.endsWith('.firebaseapp.com')) {
      base = 'https://kiosk-$host';
    } else {
      base = 'https://kiosk.$host';
    }
    if (_selectedBranchId.isEmpty) return base;
    return '$base/?branch=${Uri.encodeQueryComponent(_selectedBranchId)}';
  }

  Widget _buildStandaloneKioskUrlCard(bool isDark) {
    final url = _standaloneKioskUrl();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF262626) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE5E7EB),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.open_in_browser_rounded,
            color: Color(0xFFC82313),
            size: 22,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Standalone Kiosk App URL',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : const Color(0xFF1A1A1A),
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  url,
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white70 : Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Kiosk URL copied to clipboard.'),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('Copy'),
          ),
          const SizedBox(width: 8),
          ElevatedButton.icon(
            onPressed: () async {
              final uri = Uri.tryParse(url);
              if (uri == null) return;
              await launchUrl(uri, mode: LaunchMode.externalApplication);
            },
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text('Open'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFC82313),
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBranchSelectorBar(dynamic colors, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF262626) : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE5E7EB),
        ),
      ),
      child: Row(
        children: [
          const Icon(Icons.store_mall_directory_rounded,
              color: Color(0xFFFFBC0D), size: 24),
          const SizedBox(width: 14),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Configuration Scope',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                ),
                Text(
                  'Manage global default kiosk rules or override for a specific branch',
                  style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection(AppConstants.collectionBranch)
                .snapshots(),
            builder: (context, snapshot) {
              final allDocs = snapshot.data?.docs ?? [];
              final docs = _isSuperAdminScope
                  ? allDocs
                  : allDocs
                      .where((d) => _assignedBranchIds.contains(d.id))
                      .toList();
              final effectiveItems = <DropdownMenuItem<String>>[
                if (_isSuperAdminScope)
                  const DropdownMenuItem(
                    value: '',
                    child: Text(
                      '🌐 Global Default (All Branches)',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ...docs.map((d) {
                  final data = d.data() as Map<String, dynamic>;
                  final name = data['name']?.toString() ?? d.id;
                  return DropdownMenuItem(
                    value: d.id,
                    child: Text(
                      '📍 $name',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  );
                }),
              ];
              final desiredValue = (!_isSuperAdminScope &&
                      _selectedBranchId.isEmpty &&
                      docs.isNotEmpty)
                  ? docs.first.id
                  : _selectedBranchId;
              final hasDesired =
                  effectiveItems.any((item) => item.value == desiredValue);
              final effectiveValue = hasDesired
                  ? desiredValue
                  : (effectiveItems.isNotEmpty ? effectiveItems.first.value : null);
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark ? Colors.white12 : const Color(0xFFD1D5DB),
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: effectiveValue,
                    borderRadius: BorderRadius.circular(12),
                    items: effectiveItems,
                    onChanged: (val) {
                      if (val != null) {
                        setState(() => _selectedBranchId = val);
                        _loadSettingsForBranch(val);
                      }
                    },
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildAvailabilityCard(dynamic colors, bool isDark) {
    return _buildCardWrapper(
      title: 'Kiosk Availability & Timers',
      icon: Icons.power_settings_new_rounded,
      iconColor: const Color(0xFF10B981),
      isDark: isDark,
      children: [
        SwitchListTile(
          title: const Text('Kiosk Enabled', style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('Master switch for the customer self-service kiosk system'),
          value: _kioskEnabled,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _kioskEnabled = val),
        ),
        const Divider(height: 1),
        SwitchListTile(
          title: const Text('Emergency Out of Service',
              style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFFDC2626))),
          subtitle: const Text('Displays out-of-service screen and blocks customer orders'),
          value: _isOutOfService,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFFDC2626),
          onChanged: (val) => setState(() => _isOutOfService = val),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _timeoutCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Inactivity Timeout (Sec)',
                  hintText: '60',
                  prefixIcon: const Icon(Icons.timer_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: TextField(
                controller: _warningCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Warning Countdown (Sec)',
                  hintText: '15',
                  prefixIcon: const Icon(Icons.hourglass_bottom_rounded),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildOrderingAndPaymentCard(dynamic colors, bool isDark) {
    return _buildCardWrapper(
      title: 'Ordering, Dining & Payment',
      icon: Icons.point_of_sale_rounded,
      iconColor: const Color(0xFF3B82F6),
      isDark: isDark,
      children: [
        CheckboxListTile(
          title: const Text('Allow Takeaway (Take Out)',
              style: TextStyle(fontWeight: FontWeight.w700)),
          value: _allowTakeaway,
          activeColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _allowTakeaway = val ?? true),
        ),
        CheckboxListTile(
          title: const Text('Allow Dine In (Eat In)',
              style: TextStyle(fontWeight: FontWeight.w700)),
          value: _allowDineIn,
          activeColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _allowDineIn = val ?? true),
        ),
        const Divider(height: 1),
        SwitchListTile(
          title: const Text('Require Table Number for Dine-In',
              style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text(
            'Customers must enter tent or table number before checkout. '
            'Automatically optional for branches set to Food Court / Counter or Hybrid in POS Order Settings.',
          ),
          value: _requireTableNumber,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _requireTableNumber = val),
        ),
        SwitchListTile(
          title: const Text('Allow Accessibility Mode',
              style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text('Shows wheelchair reach button to lower on-screen buttons'),
          value: _allowAccessibility,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _allowAccessibility = val),
        ),
        const Divider(height: 1),
        SwitchListTile(
          title: const Text('Enable "Pay Here" (Card Terminal)',
              style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text(
              'Requires a connected EFTPOS terminal. Leave off to use the Pay at Cashier flow.'),
          value: _enablePayHere,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _enablePayHere = val),
        ),
        SwitchListTile(
          title: const Text('Enable "Pay at Cashier"',
              style: TextStyle(fontWeight: FontWeight.w700)),
          subtitle: const Text(
              'Order is saved as pending; customer pays at cashier, gets receipt, and order moves to preparing.'),
          value: _enablePayAtCounter,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFFFFBC0D),
          onChanged: (val) => setState(() => _enablePayAtCounter = val),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _taxPercentCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Tax / VAT Percent (%)',
            hintText: '0.0',
            prefixIcon: const Icon(Icons.percent_rounded),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ],
    );
  }

  Widget _buildSecurityCard(dynamic colors, bool isDark) {
    return _buildCardWrapper(
      title: 'Security & Manager PIN',
      icon: Icons.shield_rounded,
      iconColor: const Color(0xFFF59E0B),
      isDark: isDark,
      children: [
        TextField(
          controller: _managerPinCtrl,
          keyboardType: TextInputType.number,
          obscureText: _obscurePin,
          decoration: InputDecoration(
            labelText: 'New Manager Exit PIN (4-6 digits)',
            hintText: 'Leave blank to keep current PIN',
            helperText: 'Stored securely as a server hash. Used on kiosk to exit or open manager controls.',
            prefixIcon: const Icon(Icons.pin_rounded),
            suffixIcon: IconButton(
              icon: Icon(_obscurePin ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              onPressed: () => setState(() => _obscurePin = !_obscurePin),
            ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ],
    );
  }

  Widget _buildLocalizationCard(dynamic colors, bool isDark) {
    return _buildCardWrapper(
      title: 'Branding & Multilingual Content',
      icon: Icons.translate_rounded,
      iconColor: const Color(0xFF8B5CF6),
      isDark: isDark,
      children: [
        TextField(
          controller: _welcomeTitleCtrl,
          decoration: InputDecoration(
            labelText: 'Welcome Title (English)',
            hintText: 'Welcome!',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _welcomeTitleArCtrl,
          textDirection: TextDirection.rtl,
          decoration: InputDecoration(
            labelText: 'Welcome Title (Arabic) / عنوان الترحيب',
            hintText: 'مرحباً بك!',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _welcomeSubtitleCtrl,
          decoration: InputDecoration(
            labelText: 'Welcome Subtitle (English)',
            hintText: 'Tap anywhere to start your order',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _welcomeSubtitleArCtrl,
          textDirection: TextDirection.rtl,
          decoration: InputDecoration(
            labelText: 'Welcome Subtitle (Arabic) / النص الترحيبي',
            hintText: 'المس الشاشة لبدء طلبك',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _outOfServiceMsgCtrl,
          maxLines: 2,
          decoration: InputDecoration(
            labelText: 'Out of Service Message (English)',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _outOfServiceMsgArCtrl,
          maxLines: 2,
          textDirection: TextDirection.rtl,
          decoration: InputDecoration(
            labelText: 'Out of Service Message (Arabic) / رسالة التوقف',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ],
    );
  }

  Widget _buildTelemetryFleetCard(dynamic colors, bool isDark) {
    return _buildCardWrapper(
      title: 'Connected Kiosk Fleet & Telemetry',
      icon: Icons.devices_rounded,
      iconColor: const Color(0xFF06B6D4),
      isDark: isDark,
      children: [
        if (!_isSuperAdminScope && _selectedBranchId.isEmpty)
          const Text(
            'Select a branch to view connected kiosk devices.',
            style: TextStyle(fontSize: 13, color: Color(0xFF6B7280)),
          )
        else
        StreamBuilder<QuerySnapshot>(
          stream: (_selectedBranchId.isNotEmpty
                  ? FirebaseFirestore.instance
                      .collection('kiosk_devices')
                      .where('branchId', isEqualTo: _selectedBranchId)
                  : FirebaseFirestore.instance.collection('kiosk_devices'))
              .orderBy('lastHeartbeat', descending: true)
              .snapshots(),
          builder: (context, snapshot) {
            final docs = snapshot.data?.docs ?? [];
            if (docs.isEmpty) {
              return Container(
                padding: const EdgeInsets.all(20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF9FAFB),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'No kiosk hardware devices registered yet.\nLaunch kiosk mode on any tablet or display to register.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF6B7280), fontSize: 13),
                ),
              );
            }

            final now = DateTime.now();

            return ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: docs.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final data = docs[index].data() as Map<String, dynamic>;
                final deviceId = data['deviceId']?.toString() ?? docs[index].id;
                final branch = data['branchId']?.toString() ?? 'Global';
                final platform = data['platform']?.toString() ?? 'Unknown';
                final isOutOfService = data['isOutOfService'] == true;
                final ts = data['lastHeartbeat'] as Timestamp?;
                final lastHeartbeat = ts?.toDate();

                final isOnline = lastHeartbeat != null &&
                    now.difference(lastHeartbeat).inMinutes < 2;

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF9FAFB),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isOnline
                          ? const Color(0xFF10B981).withValues(alpha: 0.3)
                          : (isDark ? Colors.white12 : const Color(0xFFE5E7EB)),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isOnline
                              ? const Color(0xFF10B981)
                              : const Color(0xFF9CA3AF),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              deviceId,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, fontSize: 13),
                            ),
                            Text(
                              'Branch: $branch • OS: $platform ${isOutOfService ? '• OUT OF SERVICE' : ''}',
                              style: TextStyle(
                                fontSize: 11,
                                color: isOutOfService
                                    ? const Color(0xFFDC2626)
                                    : const Color(0xFF6B7280),
                                fontWeight: isOutOfService
                                    ? FontWeight.w700
                                    : FontWeight.normal,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        isOnline
                            ? 'ONLINE'
                            : (lastHeartbeat != null
                                ? '${now.difference(lastHeartbeat).inMinutes}m ago'
                                : 'OFFLINE'),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: isOnline
                              ? const Color(0xFF10B981)
                              : const Color(0xFF9CA3AF),
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        ),
      ],
    );
  }

  Widget _buildCardWrapper({
    required String title,
    required IconData icon,
    required Color iconColor,
    required bool isDark,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF262626) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isDark ? Colors.white10 : const Color(0xFFE5E7EB),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: iconColor, size: 20),
              ),
              const SizedBox(width: 12),
              Text(
                title,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 18),
          ...children,
        ],
      ),
    );
  }

  Widget _buildSaveButton(dynamic colors) {
    return SizedBox(
      height: 54,
      child: ElevatedButton(
        onPressed: _isSaving ? null : _save,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFFFFBC0D),
          foregroundColor: const Color(0xFF1E1E1E),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          elevation: 0,
        ),
        child: _isSaving
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF1E1E1E)),
                ),
              )
            : const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.save_rounded, size: 20),
                  SizedBox(width: 8),
                  Text(
                    'SAVE KIOSK CONFIGURATION',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
