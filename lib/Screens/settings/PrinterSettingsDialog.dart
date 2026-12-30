import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../constants.dart';
import '../../services/print/printer_config_service.dart';
import '../../Widgets/BranchFilterService.dart';
import '../../Widgets/PrintingService.dart';
import '../../main.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
import '../pos/components/cash_drawer_close_guard.dart';

class PrinterSettingsDialog extends StatefulWidget {
  const PrinterSettingsDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => const Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: PrinterSettingsDialog(),
      ),
    );
  }

  @override
  State<PrinterSettingsDialog> createState() => _PrinterSettingsDialogState();
}

class _PrinterSettingsDialogState extends State<PrinterSettingsDialog> {
  bool _testingReceipt = false;
  bool _testingKitchen = false;
  bool _testingDrinks = false;
  bool _testingDesserts = false;
  bool _testingCashDrawer = false;
  bool _checkingDrawerStatus = false;
  CashDrawerStatusResult? _lastDrawerStatusResult;
  bool _testingVfd = false;
  bool _checkingAgent = false;
  List<({String id, String name})> _menuCategories = const [];
  bool _loadingCategories = false;
  late final TextEditingController _vfdWelcome1Controller;
  late final TextEditingController _vfdWelcome2Controller;
  late final TextEditingController _drawerHostController;

  @override
  void initState() {
    super.initState();
    final cfg = context.read<PrinterConfigService>();
    _vfdWelcome1Controller =
        TextEditingController(text: cfg.vfdWelcomeLine1);
    _vfdWelcome2Controller =
        TextEditingController(text: cfg.vfdWelcomeLine2);
    _drawerHostController =
        TextEditingController(text: cfg.drawerPrinterHostOverride ?? '');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final svc = context.read<PrinterConfigService>();
      svc.refreshPrinters();
      svc.checkAgentHealth();
      svc.refreshSerialPorts();
      try {
        final filter = context.read<BranchFilterService>();
        final scope = context.read<UserScopeService>();
        final branchId = filter.effectiveSelectedBranchId(scope.branchIds);
        svc.bindWorkflowBranch(branchId);
      } catch (_) {
        svc.ensureWorkflowSynced();
      }
      _loadMenuCategories();
    });
  }

  Future<void> _loadMenuCategories() async {
    if (_loadingCategories) return;
    setState(() => _loadingCategories = true);
    try {
      final snap = await FirebaseFirestore.instance
          .collection(AppConstants.collectionMenuCategories)
          .get()
          .timeout(const Duration(seconds: 4));
      final parsed = <({String id, String name})>[];
      for (final doc in snap.docs) {
        final name = (doc.data()['name'] ?? doc.data()['title'] ?? '')
            .toString()
            .trim();
        if (name.isNotEmpty) {
          parsed.add((id: doc.id, name: name));
        }
      }
      parsed.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (mounted) {
        setState(() => _menuCategories = parsed);
      }
    } catch (_) {
      // Optional UI enhancement — auto-matching still works offline.
    } finally {
      if (mounted) setState(() => _loadingCategories = false);
    }
  }

  @override
  void dispose() {
    _vfdWelcome1Controller.dispose();
    _vfdWelcome2Controller.dispose();
    _drawerHostController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final printerService = context.watch<PrinterConfigService>();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Center(
      child: ConstrainedBox(
        constraints: ResponsiveHelper.dialogConstraints(
          context,
          maxWidth: 680,
          maxHeight: 780,
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        ),
        child: Container(
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.08),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.12),
                blurRadius: 32,
                offset: const Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header
              _buildHeader(context, colors, printerService),
              const Divider(height: 1),

              // Content Body
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                  children: [
                    // QorePrint Agent Status Card
                    _buildAgentStatusBanner(context, colors, printerService),

                    const SizedBox(height: 16),

                    // Receipt Printer Section
                    _buildSlotSection(
                      context: context,
                      colors: colors,
                      printerService: printerService,
                      slot: PrinterSlot.receipt,
                      title: 'Receipt Printer',
                      subtitle: 'Customer tax invoices, receipts & QR codes',
                      icon: Icons.receipt_long_rounded,
                      accentColor: const Color(0xFF3B82F6),
                      isTesting: _testingReceipt,
                      onTestPrint: () async {
                        setState(() => _testingReceipt = true);
                        try {
                          await PrintingService.testPrint(context, PrinterSlot.receipt);
                        } finally {
                          if (mounted) setState(() => _testingReceipt = false);
                        }
                      },
                    ),

                    const SizedBox(height: 20),

                    // Kitchen Printer Section
                    _buildSlotSection(
                      context: context,
                      colors: colors,
                      printerService: printerService,
                      slot: PrinterSlot.kitchen,
                      title: 'Kitchen Printer (KOT)',
                      subtitle: 'Kitchen prep tickets, rounds & item modifiers',
                      icon: Icons.restaurant_rounded,
                      accentColor: const Color(0xFF10B981),
                      isTesting: _testingKitchen,
                      onTestPrint: () async {
                        setState(() => _testingKitchen = true);
                        try {
                          await PrintingService.testPrint(context, PrinterSlot.kitchen);
                        } finally {
                          if (mounted) setState(() => _testingKitchen = false);
                        }
                      },
                    ),

                    const SizedBox(height: 16),

                    // KOT Station Splitting (Drinks / Beverages & Desserts)
                    _buildKotStationSplittingSection(
                        context, colors, printerService),

                    if (printerService.separateDrinksKot) ...[
                      const SizedBox(height: 16),
                      _buildSlotSection(
                        context: context,
                        colors: colors,
                        printerService: printerService,
                        slot: PrinterSlot.drinks,
                        title: (printerService.separateDrinksKot &&
                                printerService.separateDessertsKot &&
                                printerService.combineDrinksAndDessertsKot)
                            ? 'Drinks & Desserts Printer'
                            : 'Drinks / Beverages Printer',
                        subtitle: (printerService.separateDrinksKot &&
                                printerService.separateDessertsKot &&
                                printerService.combineDrinksAndDessertsKot)
                            ? 'Prints Drinks & Desserts together on one ticket (or use Kitchen printer)'
                            : 'Separate ticket for drinks & beverages (or use Kitchen printer)',
                        icon: Icons.local_bar_rounded,
                        accentColor: const Color(0xFF0EA5E9),
                        noneLabel: 'Same as Kitchen Printer (KOT)',
                        isTesting: _testingDrinks,
                        onTestPrint: () async {
                          setState(() => _testingDrinks = true);
                          try {
                            await PrintingService.testPrint(
                              context,
                              PrinterSlot.drinks,
                            );
                          } finally {
                            if (mounted) {
                              setState(() => _testingDrinks = false);
                            }
                          }
                        },
                      ),
                    ],

                    if (printerService.separateDessertsKot &&
                        (!printerService.separateDrinksKot ||
                            !printerService.combineDrinksAndDessertsKot)) ...[
                      const SizedBox(height: 16),
                      _buildSlotSection(
                        context: context,
                        colors: colors,
                        printerService: printerService,
                        slot: PrinterSlot.desserts,
                        title: 'Desserts Printer',
                        subtitle:
                            'Separate ticket for desserts (or use Kitchen printer)',
                        icon: Icons.icecream_rounded,
                        accentColor: const Color(0xFFEC4899),
                        noneLabel: 'Same as Kitchen Printer (KOT)',
                        isTesting: _testingDesserts,
                        onTestPrint: () async {
                          setState(() => _testingDesserts = true);
                          try {
                            await PrintingService.testPrint(
                              context,
                              PrinterSlot.desserts,
                            );
                          } finally {
                            if (mounted) {
                              setState(() => _testingDesserts = false);
                            }
                          }
                        },
                      ),
                    ],

                    const SizedBox(height: 20),

                    // Cash Drawer (Till) Section
                    _buildCashDrawerSection(context, colors, printerService),

                    const SizedBox(height: 20),

                    // 2-Line VFD Customer Pole Display Section
                    _buildVfdDisplaySection(context, colors, printerService),

                    const SizedBox(height: 20),

                    // Paper & Layout Settings
                    _buildPaperSettings(context, colors, printerService),

                    const SizedBox(height: 20),

                    // Automation Triggers Section
                    _buildWorkflowSettings(context, colors, printerService),
                  ],
                ),
              ),

              // Footer
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Changes save automatically',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                    ElevatedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text('Done', style: TextStyle(fontWeight: FontWeight.bold)),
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

  Widget _buildHeader(BuildContext context, AppThemeColors colors, PrinterConfigService printerService) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.print_rounded, color: colors.primary, size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Thermal Printer Settings',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Configure dual-slot thermal printers (Receipt & Kitchen)',
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (printerService.isLoading)
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              tooltip: 'Scan for printers',
              onPressed: () => printerService.refreshPrinters(),
            ),
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildAgentStatusBanner(
    BuildContext context,
    AppThemeColors colors,
    PrinterConfigService printerService,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isConnected = printerService.isAgentConnected;

    if (isConnected) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: const Color(0xFF10B981).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: const Color(0xFF10B981).withValues(alpha: 0.3),
          ),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF10B981).withValues(alpha: 0.2),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.bolt_rounded,
                    color: Color(0xFF10B981),
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          const Text(
                            'QoreHardware Agent Connected',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF10B981),
                            ),
                          ),
                          const Icon(Icons.check_circle_rounded,
                              size: 14, color: Color(0xFF10B981)),
                          if (printerService.agentVersion != null &&
                              printerService.agentVersion!.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: (printerService.isAgentLegacy
                                        ? Colors.orange
                                        : const Color(0xFF10B981))
                                    .withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: (printerService.isAgentLegacy
                                          ? Colors.orange
                                          : const Color(0xFF10B981))
                                      .withValues(alpha: 0.45),
                                ),
                              ),
                              child: Text(
                                printerService.isAgentLegacy
                                    ? 'v${printerService.agentVersion} • Update Recommended'
                                    : 'v${printerService.agentVersion}',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: printerService.isAgentLegacy
                                      ? Colors.orange.shade800
                                      : const Color(0xFF10B981),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        printerService.agentVersion != null &&
                                printerService.agentVersion!.isNotEmpty
                            ? 'QoreHardware v${printerService.agentVersion} active on this device. KOTs and Receipts print silently, and cash drawer kick is enabled.'
                            : 'Thermal printing and Electronic Cash Drawer are ACTIVE on this device. KOTs and Receipts print silently, and cash drawer kick is enabled.',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: _checkingAgent
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.refresh_rounded, size: 18),
                  tooltip: 'Refresh Printers',
                  onPressed: () async {
                    setState(() => _checkingAgent = true);
                    await printerService.refreshAgentPrinters();
                    if (mounted) setState(() => _checkingAgent = false);
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.download_rounded, size: 14),
                  label: const Text('Download Agent for Another PC', style: TextStyle(fontSize: 11)),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF10B981),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  ),
                  onPressed: () async {
                    final url = Uri.parse('/downloads/QoreHardware-Setup.zip');
                    await launchUrl(url, mode: LaunchMode.platformDefault);
                  },
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF59E0B).withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFFF59E0B).withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.print_outlined,
                  color: Color(0xFFF59E0B),
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Enable 100% Silent Auto-Print',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFFF59E0B),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'To route KOTs to Kitchen & Receipts to Counter silently without Chrome print popups, run the background print agent on this PC.',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                icon: const Icon(Icons.download_rounded, size: 16),
                label: const Text('Download QoreHardware Setup (.zip)'),
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFF59E0B),
                  foregroundColor: Colors.black,
                  textStyle: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  final url = Uri.parse('/downloads/QoreHardware-Setup.zip');
                  await launchUrl(url, mode: LaunchMode.platformDefault);
                },
              ),
              OutlinedButton.icon(
                icon: _checkingAgent
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Check Connection'),
                style: OutlinedButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  setState(() => _checkingAgent = true);
                  final ok = await printerService.checkAgentHealth();
                  if (mounted) {
                    setState(() => _checkingAgent = false);
                  }
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(ok
                          ? '✅ QoreHardware Agent connected!'
                          : '⚠️ Agent not detected. Make sure QoreHardware is running & allow Local Network Access in Chrome Site Settings.'),
                      duration: const Duration(seconds: 3),
                    ),
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: isDark ? 0.2 : 0.04),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isDark ? Colors.white12 : Colors.black.withValues(alpha: 0.08),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.help_outline_rounded,
                        size: 15, color: Color(0xFFF59E0B)),
                    SizedBox(width: 6),
                    Text(
                      'Quick 2-Step Setup:',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '1. Click "Download QoreHardware Setup (.zip)" above.\n'
                  '2. Extract the folder and double-click "Install-QoreHardware.bat" once.\n'
                  '• That\'s it! Runs 100% invisibly in the background and auto-starts every morning on Windows boot.',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.4,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSlotSection({
    required BuildContext context,
    required AppThemeColors colors,
    required PrinterConfigService printerService,
    required PrinterSlot slot,
    required String title,
    required String subtitle,
    required IconData icon,
    required Color accentColor,
    required bool isTesting,
    required VoidCallback onTestPrint,
    String? noneLabel,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isAgent = printerService.isAgentConnected;
    final configuredName = printerService.getPrinterName(slot);
    final configuredUrl = printerService.getPrinterUrl(slot);
    final isSilent = printerService.isSilentEnabled(slot);
    final availablePrinters = printerService.printers;
    final agentPrinters = printerService.agentPrinters;

    // Check if configured printer is present and physically online/ready
    final isConfigured = (configuredName != null && configuredName.trim().isNotEmpty) ||
        (configuredUrl != null && configuredUrl.trim().isNotEmpty);
    final isOnline = isAgent
        ? printerService.isPrinterOnline(configuredName)
        : (configuredUrl != null && availablePrinters.any((p) => p.url == configuredUrl));

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Slot title row
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: accentColor, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(
                          fontSize: 12, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              if (isConfigured)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: isOnline
                        ? Colors.green.withValues(alpha: 0.12)
                        : Colors.amber.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isOnline ? Colors.green : Colors.amber.shade800,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        isOnline ? 'Ready' : 'Offline / Unplugged',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color:
                              isOnline ? Colors.green : Colors.amber[800],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),

          const SizedBox(height: 16),

          // Printer selector dropdown
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Assigned Printer',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colors.textSecondary,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isDark
                        ? Colors.white12
                        : Colors.black.withValues(alpha: 0.1),
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: isAgent
                      ? DropdownButton<String?>(
                          value: (configuredName != null &&
                                  configuredName.trim().isNotEmpty)
                              ? (agentPrinters.firstWhere(
                                    (p) =>
                                        p.toLowerCase() ==
                                        configuredName.trim().toLowerCase(),
                                    orElse: () => configuredName,
                                  ))
                              : null,
                          isExpanded: true,
                          hint: Text(
                            agentPrinters.isEmpty
                                ? 'Scanning Windows printers...'
                                : 'Select a thermal printer...',
                            style: TextStyle(
                                fontSize: 13, color: colors.textSecondary),
                          ),
                          icon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 20),
                          items: [
                            DropdownMenuItem<String?>(
                              value: null,
                              child: Text(
                                noneLabel ?? 'None (Browser Default)',
                                style: TextStyle(
                                    fontSize: 13,
                                    color: colors.textSecondary),
                              ),
                            ),
                            if (configuredName != null &&
                                configuredName.trim().isNotEmpty &&
                                !agentPrinters.any((p) =>
                                    p.toLowerCase() ==
                                    configuredName.trim().toLowerCase()))
                              DropdownMenuItem<String?>(
                                value: configuredName,
                                child: Row(
                                  children: [
                                    Icon(Icons.sync_rounded,
                                        size: 16,
                                        color: Colors.amber.shade800),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '$configuredName (Saved · Reconnecting...)',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: colors.textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ...agentPrinters.map((name) {
                              final isPos = name.toLowerCase().contains('pos') ||
                                  name.toLowerCase().contains('thermal') ||
                                  name.toLowerCase().contains('80') ||
                                  name.toLowerCase().contains('58');
                              final isThisOnline = printerService.isPrinterOnline(name);
                              return DropdownMenuItem<String?>(
                                value: name,
                                child: Row(
                                  children: [
                                    Icon(
                                      isThisOnline
                                          ? (isPos
                                              ? Icons.receipt_rounded
                                              : Icons.print_outlined)
                                          : Icons.power_off_outlined,
                                      size: 16,
                                      color: isThisOnline
                                          ? (isPos
                                              ? const Color(0xFF10B981)
                                              : Colors.blueAccent)
                                          : Colors.amber.shade800,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        isThisOnline ? name : '$name (Offline)',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: isThisOnline
                                              ? colors.textPrimary
                                              : colors.textMuted,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (isPos)
                                      Container(
                                        margin:
                                            const EdgeInsets.only(left: 6),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: (isThisOnline
                                                  ? const Color(0xFF10B981)
                                                  : Colors.amber)
                                              .withValues(alpha: 0.12),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          isThisOnline ? 'Thermal POS' : 'Offline',
                                          style: TextStyle(
                                              fontSize: 10,
                                              color: isThisOnline
                                                  ? const Color(0xFF10B981)
                                                  : Colors.amber.shade800),
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            }),
                          ],
                          onChanged: (newName) {
                            printerService.setCustomPrinterName(
                                slot, newName);
                          },
                        )
                      : DropdownButton<String?>(
                          value: configuredUrl,
                          isExpanded: true,
                          hint: Text(
                            'Select a thermal printer...',
                            style: TextStyle(
                                fontSize: 13, color: colors.textSecondary),
                          ),
                          icon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 20),
                          items: [
                            DropdownMenuItem<String?>(
                              value: null,
                              child: Text(
                                noneLabel ?? 'None (System Print Dialog Default)',
                                style: TextStyle(
                                    fontSize: 13,
                                    color: colors.textSecondary),
                              ),
                            ),
                            ...availablePrinters.map((printer) {
                              return DropdownMenuItem<String?>(
                                value: printer.url,
                                child: Row(
                                  children: [
                                    const Icon(Icons.print_outlined,
                                        size: 16, color: Colors.blueAccent),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        printer.name,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: colors.textPrimary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (printer.isDefault)
                                      Container(
                                        margin:
                                            const EdgeInsets.only(left: 6),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: Colors.blue
                                              .withValues(alpha: 0.12),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: const Text(
                                          'OS Default',
                                          style: TextStyle(
                                              fontSize: 10,
                                              color: Colors.blue),
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            }),
                          ],
                          onChanged: (newUrl) {
                            if (newUrl == null) {
                              printerService.setPrinter(slot, null);
                            } else {
                              final printer = availablePrinters
                                  .firstWhere((p) => p.url == newUrl);
                              printerService.setPrinter(slot, printer);
                            }
                          },
                        ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 2),
                child: Text(
                  isAgent
                      ? '⚡ Silent auto-printing active for this slot via QorePrint'
                      : 'ℹ️ Web prints via browser dialog (run QorePrint for silent direct printing)',
                  style: TextStyle(
                    fontSize: 11,
                    fontStyle: FontStyle.italic,
                    color: isAgent
                        ? const Color(0xFF10B981)
                        : colors.textSecondary.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Silent print toggle & test print row
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    Switch(
                      value: isAgent || isSilent,
                      activeColor: accentColor,
                      onChanged: isAgent
                          ? null
                          : (configuredUrl == null
                              ? null
                              : (enabled) => printerService.setSilentPrint(
                                  slot, enabled)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Silent Direct Print',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: colors.textPrimary,
                            ),
                          ),
                          Text(
                            isAgent
                                ? 'Enabled automatically via QorePrint'
                                : 'Requires QorePrint agent or desktop app',
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: isTesting ? null : onTestPrint,
                icon: isTesting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check_circle_outline_rounded, size: 16),
                label: Text(
                  isTesting ? 'Printing...' : 'Test Print',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: accentColor,
                  side: BorderSide(
                    color: isTesting
                        ? Colors.grey.withValues(alpha: 0.3)
                        : accentColor.withValues(alpha: 0.5),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPaperSettings(
    BuildContext context,
    AppThemeColors colors,
    PrinterConfigService printerService,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.03) : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.purple.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.newspaper_rounded, color: Colors.purple, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Paper Roll Format',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Standard thermal roll width used for receipts and KOTs',
                      style: TextStyle(fontSize: 12, color: colors.textSecondary),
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
                child: _buildPaperOption(
                  colors: colors,
                  title: '80 mm (3-1/8")',
                  subtitle: 'Standard Restaurant POS',
                  isSelected: printerService.paperSize == ThermalPaperSize.roll80,
                  onTap: () => printerService.setPaperSize(ThermalPaperSize.roll80),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildPaperOption(
                  colors: colors,
                  title: '58 mm (2-1/4")',
                  subtitle: 'Compact Mobile Thermal',
                  isSelected: printerService.paperSize == ThermalPaperSize.roll58,
                  onTap: () => printerService.setPaperSize(ThermalPaperSize.roll58),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPaperOption({
    required AppThemeColors colors,
    required String title,
    required String subtitle,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? colors.primary.withValues(alpha: 0.08) : colors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? colors.primary : Colors.grey.withValues(alpha: 0.2),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              isSelected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: isSelected ? colors.primary : Colors.grey,
              size: 18,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: isSelected ? colors.primary : colors.textPrimary,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 10,
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKotStationSplittingSection(
    BuildContext context,
    AppThemeColors colors,
    PrinterConfigService printerService,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF0EA5E9).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.call_split_rounded,
                  color: Color(0xFF0EA5E9),
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'KOT Station Splitting',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Print Drinks/Beverages and Desserts on separate KOT tickets with full table & customer details',
                      style:
                          TextStyle(fontSize: 12, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.separateDrinksKot,
            activeThumbColor: colors.primary,
            title: Text(
              'Separate Drinks / Beverages KOT',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'OFF by default. When ON, drinks print as a separate ticket after food (to the Drinks printer or Kitchen printer).',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setSeparateDrinksKot(val),
          ),
          if (printerService.separateDrinksKot &&
              _menuCategories.isNotEmpty) ...[
            const SizedBox(height: 4),
            _buildCategoryOverrideChips(
              colors: colors,
              label:
                  'Drinks categories (optional — leave empty to auto-match):',
              selectedIds: printerService.drinksCategoryIds,
              otherStationIds: printerService.dessertsCategoryIds,
              accentColor: const Color(0xFF0EA5E9),
              onChanged: (ids) => printerService.setDrinksCategoryIds(ids),
            ),
          ],
          const Divider(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.separateDessertsKot,
            activeThumbColor: colors.primary,
            title: Text(
              'Separate Desserts KOT',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'OFF by default. When ON, desserts print as a separate ticket after food (to the Desserts printer or Kitchen printer).',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setSeparateDessertsKot(val),
          ),
          if (printerService.separateDessertsKot &&
              _menuCategories.isNotEmpty) ...[
            const SizedBox(height: 4),
            _buildCategoryOverrideChips(
              colors: colors,
              label:
                  'Desserts categories (optional — leave empty to auto-match):',
              selectedIds: printerService.dessertsCategoryIds,
              otherStationIds: printerService.drinksCategoryIds,
              accentColor: const Color(0xFFEC4899),
              onChanged: (ids) => printerService.setDessertsCategoryIds(ids),
            ),
          ],
          if (printerService.separateDrinksKot &&
              printerService.separateDessertsKot) ...[
            const Divider(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: printerService.combineDrinksAndDessertsKot,
              activeThumbColor: colors.primary,
              title: Text(
                'Combine Drinks & Desserts on one KOT',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
              subtitle: Text(
                'ON (default): 2 tickets total — Kitchen KOT + Drinks & Desserts KOT. OFF: 3 separate tickets with a dedicated Desserts printer.',
                style: TextStyle(fontSize: 11, color: colors.textSecondary),
              ),
              onChanged: (val) =>
                  printerService.setCombineDrinksAndDessertsKot(val),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCategoryOverrideChips({
    required AppThemeColors colors,
    required String label,
    required List<String> selectedIds,
    required List<String> otherStationIds,
    required Color accentColor,
    required ValueChanged<List<String>> onChanged,
  }) {
    final selectedSet = selectedIds.toSet();
    final otherSet = otherStationIds.toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final cat in _menuCategories)
              if (!otherSet.contains(cat.id))
                FilterChip(
                  label: Text(cat.name, style: const TextStyle(fontSize: 11.5)),
                  selected: selectedSet.contains(cat.id),
                  selectedColor: accentColor.withValues(alpha: 0.18),
                  checkmarkColor: accentColor,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  onSelected: (isSelected) {
                    final next = List<String>.from(selectedIds);
                    if (isSelected) {
                      if (!next.contains(cat.id)) next.add(cat.id);
                    } else {
                      next.remove(cat.id);
                    }
                    onChanged(next);
                  },
                ),
          ],
        ),
      ],
    );
  }

  Widget _buildWorkflowSettings(
    BuildContext context,
    AppThemeColors colors,
    PrinterConfigService printerService,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.03) : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.bolt_rounded, color: Colors.orange, size: 18),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Automation & Print Triggers',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Control when tickets and receipts print automatically (synced per branch in Firebase)',
                      style: TextStyle(fontSize: 12, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: (printerService.workflowLastSyncError != null
                          ? const Color(0xFFEF4444)
                          : (printerService.isWorkflowSynced
                              ? const Color(0xFF10B981)
                              : const Color(0xFFF59E0B)))
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      printerService.workflowLastSyncError != null
                          ? Icons.cloud_off_rounded
                          : (printerService.isWorkflowSynced
                              ? Icons.cloud_done_rounded
                              : Icons.sync_rounded),
                      size: 12,
                      color: printerService.workflowLastSyncError != null
                          ? const Color(0xFFDC2626)
                          : (printerService.isWorkflowSynced
                              ? const Color(0xFF059669)
                              : const Color(0xFFD97706)),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      printerService.workflowLastSyncError != null
                          ? 'Sync error'
                          : (printerService.isWorkflowSynced
                              ? (printerService.workflowBranchId != null
                                  ? 'Branch synced'
                                  : 'Global synced')
                              : 'Local only'),
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: printerService.workflowLastSyncError != null
                            ? const Color(0xFFDC2626)
                            : (printerService.isWorkflowSynced
                                ? const Color(0xFF059669)
                                : const Color(0xFFD97706)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Trigger 1: Auto-print KOT on POS submit (Send to Kitchen)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoPrintKotOnPosSubmit,
            activeColor: colors.primary,
            title: Text(
              'Auto-print KOT on POS Submit (Optional)',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Disabled by default. When disabled, KOT tickets print only after the kitchen or staff accepts the order.',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) =>
                printerService.setAutoPrintKotOnPosSubmit(val),
          ),

          const Divider(height: 16),

          // Trigger 1b: Also print KOT at POS printer (default: OFF)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.alsoPrintKotAtPos,
            activeColor: colors.primary,
            title: Text(
              'Also print KOT at POS',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Default OFF. Kitchen printers print only KOTs and the POS printer prints only customer bills. Turn on for small cafés/QSRs that want a KOT copy at the POS printer.',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setAlsoPrintKotAtPos(val),
          ),

          const Divider(height: 16),

          // Trigger 2: Auto-print KOT on order accept
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoPrintKotOnAccept,
            activeColor: colors.primary,
            title: Text(
              'Auto-print KOT on Online Order Accept',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Sends prep ticket to kitchen printer as soon as an incoming order is accepted',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setAutoPrintKotOnAccept(val),
          ),

          const Divider(height: 16),

          // Trigger 2: Auto-print Receipt on payment
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoPrintReceiptOnPayment,
            activeColor: colors.primary,
            title: Text(
              'Auto-print Receipt on POS Payment',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Immediately prints tax invoice to receipt printer when payment is completed',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setAutoPrintReceiptOnPayment(val),
          ),

          const Divider(height: 16),

          // Trigger 3: Auto-print Receipt on accept
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoPrintReceiptOnAccept,
            activeColor: colors.primary,
            title: Text(
              'Auto-print Customer Receipt on Order Accept',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Prints full customer receipt immediately upon order acceptance (usually disabled)',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setAutoPrintReceiptOnAccept(val),
          ),
        ],
      ),
    );
  }

  Widget _buildCashDrawerSection(
    BuildContext context,
    AppThemeColors colors,
    PrinterConfigService printerService,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final receiptPrinter = printerService.receiptPrinterName;
    final isReceiptConfigured =
        receiptPrinter != null && receiptPrinter.trim().isNotEmpty;
    final isConnected = printerService.isAgentConnected;

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white10
              : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.point_of_sale_rounded,
                    color: Colors.amber, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Cash Drawer (Physical Till)',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Connected via RJ11/RJ12 cable to Receipt Printer Drawer Kick (DK) port',
                      style: TextStyle(
                          fontSize: 12, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              ElevatedButton.icon(
                icon: _testingCashDrawer
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.bolt_rounded, size: 16),
                label: const Text('Test Drawer',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.amber[800],
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: _testingCashDrawer
                    ? null
                    : () async {
                        setState(() => _testingCashDrawer = true);
                        try {
                          final result =
                              await printerService.kickCashDrawerWithRetry(
                            markNeedsClose: false,
                            reason: 'test_drawer',
                          );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  result.success
                                      ? '⚡ Kick pulse sent! Cash drawer should be open.'
                                      : '⚠️ ${result.message}',
                                ),
                                backgroundColor: result.success
                                    ? Colors.green[700]
                                    : Colors.red[700],
                                duration: const Duration(seconds: 4),
                              ),
                            );
                          }
                        } finally {
                          if (mounted) {
                            setState(() => _testingCashDrawer = false);
                          }
                        }
                      },
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Hardware status notice
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isReceiptConfigured
                  ? (isConnected
                      ? Colors.green.withValues(alpha: 0.08)
                      : Colors.orange.withValues(alpha: 0.08))
                  : Colors.red.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isReceiptConfigured
                    ? (isConnected
                        ? Colors.green.withValues(alpha: 0.25)
                        : Colors.orange.withValues(alpha: 0.25))
                    : Colors.red.withValues(alpha: 0.25),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isReceiptConfigured
                      ? Icons.check_circle_outline
                      : Icons.error_outline,
                  size: 16,
                  color: isReceiptConfigured
                      ? (isConnected ? Colors.green : Colors.orange)
                      : Colors.red,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isReceiptConfigured
                        ? 'Target Printer: $receiptPrinter'
                        : 'No Receipt Printer configured. Assign a receipt printer above to trigger the cash drawer.',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // Trigger 1: Auto-kick on cash checkout
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoKickDrawerOnPayment,
            activeColor: colors.primary,
            title: Text(
              'Auto-open drawer on Cash Payment',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Immediately pops the till open when Cash or Split-Cash payment is tendered in POS',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) =>
                printerService.setAutoKickDrawerOnPayment(val),
          ),

          const Divider(height: 16),

          // Trigger 2: Auto-kick on register open / close
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoKickDrawerOnRegister,
            activeColor: colors.primary,
            title: Text(
              'Auto-open drawer on Register Open & Close',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Opens drawer so cashier can count opening float and end-of-shift reconciliation cash',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) =>
                printerService.setAutoKickDrawerOnRegister(val),
          ),

          const Divider(height: 16),

          // Pin configuration
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Solenoid Kick Pulse Pin',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      'Pin 2 is standard for 95% of Epson, Star, Rongta, and Xprinter drawers',
                      style: TextStyle(
                          fontSize: 11, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              DropdownButton<int>(
                value: printerService.drawerPin,
                dropdownColor: colors.surfaceRaised,
                underline: const SizedBox(),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Pin 2 (Standard)')),
                  DropdownMenuItem(value: 1, child: Text('Pin 5 (Secondary)')),
                ],
                onChanged: (val) {
                  if (val != null) printerService.setDrawerPin(val);
                },
              ),
            ],
          ),

          const Divider(height: 20),

          // Close-drawer guard before next payment
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.requireDrawerCloseBeforePayment,
            activeColor: colors.primary,
            title: Text(
              'Require drawer closed before next payment',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Blocks starting the next payment until the drawer is closed (physical sensor on LAN/COM, manual popup on USB)',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) =>
                printerService.setRequireDrawerCloseBeforePayment(val),
          ),

          if (printerService.requireDrawerCloseBeforePayment) ...[
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Detection Mode',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: colors.textPrimary,
                        ),
                      ),
                      Text(
                        'Auto polls LAN/COM sensor first and falls back to Software Reminder on USB',
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                DropdownButton<CashDrawerCloseCheckMode>(
                  value: printerService.drawerCloseCheckMode,
                  dropdownColor: colors.surfaceRaised,
                  underline: const SizedBox(),
                  items: const [
                    DropdownMenuItem(
                      value: CashDrawerCloseCheckMode.auto,
                      child: Text('Auto (Sensor + Fallback)'),
                    ),
                    DropdownMenuItem(
                      value: CashDrawerCloseCheckMode.physical,
                      child: Text('Physical Sensor Only'),
                    ),
                    DropdownMenuItem(
                      value: CashDrawerCloseCheckMode.software,
                      child: Text('Software Reminder Only'),
                    ),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      printerService.setDrawerCloseCheckMode(val);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _drawerHostController,
                    style: TextStyle(fontSize: 12, color: colors.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'Printer LAN IP Override (optional)',
                      hintText: 'Leave blank to auto-detect (e.g. 192.168.1.50)',
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onSubmitted: (val) =>
                        printerService.setDrawerPrinterHostOverride(val),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () {
                    printerService.setDrawerPrinterHostOverride(
                      _drawerHostController.text,
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Saved drawer printer IP override.'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  },
                  child: const Text('Save'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: printerService.drawerSensorInvertPolarity,
              activeColor: colors.primary,
              title: Text(
                'Invert drawer sensor polarity',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: colors.textPrimary,
                ),
              ),
              subtitle: Text(
                'Enable only if Check Status shows Open when the drawer is shut',
                style: TextStyle(fontSize: 11, color: colors.textSecondary),
              ),
              onChanged: (val) =>
                  printerService.setDrawerSensorInvertPolarity(val),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  icon: _checkingDrawerStatus
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sensors_rounded, size: 16),
                  label: const Text('Check Status'),
                  onPressed: _checkingDrawerStatus
                      ? null
                      : () async {
                          await printerService.setDrawerPrinterHostOverride(
                            _drawerHostController.text,
                          );
                          setState(() => _checkingDrawerStatus = true);
                          try {
                            final status =
                                await printerService.checkCashDrawerStatus();
                            if (mounted) {
                              setState(() => _lastDrawerStatusResult = status);
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _checkingDrawerStatus = false);
                            }
                          }
                        },
                ),
                if (_lastDrawerStatusResult != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: (_lastDrawerStatusResult!.supported
                              ? (_lastDrawerStatusResult!.isOpen == true
                                  ? Colors.red
                                  : Colors.green)
                              : Colors.amber)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: (_lastDrawerStatusResult!.supported
                                ? (_lastDrawerStatusResult!.isOpen == true
                                    ? Colors.red
                                    : Colors.green)
                                : Colors.amber)
                            .withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      CashDrawerCloseGuard.describeStatus(
                        _lastDrawerStatusResult!,
                      ),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: _lastDrawerStatusResult!.supported
                            ? (_lastDrawerStatusResult!.isOpen == true
                                ? Colors.red.shade700
                                : Colors.green.shade700)
                            : Colors.amber.shade900,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildVfdDisplaySection(
    BuildContext context,
    AppThemeColors colors,
    PrinterConfigService printerService,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final selectedPort = printerService.vfdPort;
    final ports = printerService.serialPorts;
    final hasSelectedPortInList =
        selectedPort != null && ports.any((p) => p.port == selectedPort);

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.03)
            : Colors.black.withValues(alpha: 0.02),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white10
              : Colors.black.withValues(alpha: 0.06),
        ),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF06B6D4).withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.desktop_windows_rounded,
                    color: Color(0xFF06B6D4), size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Customer Pole Display (2-Line VFD)',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      '20x2 USB/Serial VFD showing live items, total, and change due',
                      style:
                          TextStyle(fontSize: 12, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              ElevatedButton.icon(
                icon: _testingVfd
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.bolt_rounded, size: 16),
                label: const Text('Test Display',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0891B2),
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: (_testingVfd || selectedPort == null)
                    ? null
                    : () async {
                        setState(() => _testingVfd = true);
                        try {
                          final ok = await printerService.testCustomerDisplay();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  ok
                                      ? '✅ Sent test message to $selectedPort! Check the rear display.'
                                      : '⚠️ Could not write to $selectedPort. Verify COM port, baud rate, and QoreHardware v2.1+.',
                                ),
                                backgroundColor:
                                    ok ? Colors.green[700] : Colors.red[700],
                                duration: const Duration(seconds: 3),
                              ),
                            );
                          }
                        } finally {
                          if (mounted) setState(() => _testingVfd = false);
                        }
                      },
              ),
            ],
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.vfdEnabled,
            activeColor: colors.primary,
            title: Text(
              'Enable 2-Line VFD Customer Display',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Automatically updates rear customer screen as items are added and paid',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) => printerService.setVfdEnabled(val),
          ),
          const Divider(height: 16),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'COM / Serial Port',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      ports.isEmpty
                          ? 'Click refresh to scan Windows COM ports via QoreHardware'
                          : '${ports.length} serial port(s) detected',
                      style:
                          TextStyle(fontSize: 11, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Refresh COM Ports',
                icon: printerService.isLoadingSerialPorts
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                onPressed: () => printerService.refreshSerialPorts(),
              ),
              const SizedBox(width: 8),
              DropdownButton<String?>(
                value: selectedPort,
                hint: const Text('Select COM port'),
                dropdownColor: colors.surfaceRaised,
                underline: const SizedBox(),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('None'),
                  ),
                  if (selectedPort != null && !hasSelectedPortInList)
                    DropdownMenuItem<String?>(
                      value: selectedPort,
                      child: Text(selectedPort),
                    ),
                  ...ports.map(
                    (p) => DropdownMenuItem<String?>(
                      value: p.port,
                      child: Text(
                        p.label.length > 32
                            ? '${p.label.substring(0, 29)}...'
                            : p.label,
                      ),
                    ),
                  ),
                ],
                onChanged: (val) => printerService.setVfdPort(val),
              ),
            ],
          ),
          const Divider(height: 16),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Baud Rate & Protocol',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    Text(
                      '9600 baud + ESC/POS works on most Epson, Posiflex, and Bixolon VFDs',
                      style:
                          TextStyle(fontSize: 11, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              DropdownButton<int>(
                value: printerService.vfdBaudRate,
                dropdownColor: colors.surfaceRaised,
                underline: const SizedBox(),
                items: const [
                  DropdownMenuItem(value: 9600, child: Text('9600')),
                  DropdownMenuItem(value: 19200, child: Text('19200')),
                  DropdownMenuItem(value: 38400, child: Text('38400')),
                ],
                onChanged: (val) {
                  if (val != null) printerService.setVfdBaudRate(val);
                },
              ),
              const SizedBox(width: 12),
              DropdownButton<String>(
                value: printerService.vfdProtocol,
                dropdownColor: colors.surfaceRaised,
                underline: const SizedBox(),
                items: const [
                  DropdownMenuItem(value: 'escpos', child: Text('ESC/POS')),
                  DropdownMenuItem(value: 'cd5220', child: Text('CD5220')),
                ],
                onChanged: (val) {
                  if (val != null) printerService.setVfdProtocol(val);
                },
              ),
            ],
          ),
          const Divider(height: 16),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _vfdWelcome1Controller,
                  maxLength: 20,
                  style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Idle Line 1 (20 chars)',
                    counterText: '',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onChanged: (_) => printerService.setVfdWelcomeLines(
                    _vfdWelcome1Controller.text,
                    _vfdWelcome2Controller.text,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _vfdWelcome2Controller,
                  maxLength: 20,
                  style: TextStyle(fontSize: 12.5, color: colors.textPrimary),
                  decoration: InputDecoration(
                    labelText: 'Idle Line 2 (20 chars)',
                    counterText: '',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onChanged: (_) => printerService.setVfdWelcomeLines(
                    _vfdWelcome1Controller.text,
                    _vfdWelcome2Controller.text,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
