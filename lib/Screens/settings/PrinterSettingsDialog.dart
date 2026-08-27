import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/print/printer_config_service.dart';
import '../../Widgets/PrintingService.dart';
import '../../theme/app_theme_tokens.dart';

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
  bool _checkingAgent = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<PrinterConfigService>().refreshPrinters();
      context.read<PrinterConfigService>().checkAgentHealth();
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final printerService = context.watch<PrinterConfigService>();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680, maxHeight: 780),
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
                      const Row(
                        children: [
                          Text(
                            'QorePrint Agent Connected',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF10B981),
                            ),
                          ),
                          SizedBox(width: 6),
                          Icon(Icons.check_circle_rounded,
                              size: 14, color: Color(0xFF10B981)),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Silent thermal printing is ACTIVE on this device. KOTs and Receipts print directly with zero browser popups.',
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
                    final url = Uri.parse('/downloads/QorePrint-Setup.zip');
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
                label: const Text('Download QorePrint Setup (.zip)'),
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
                  final url = Uri.parse('/downloads/QorePrint-Setup.zip');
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
                          ? '✅ QorePrint Agent connected!'
                          : '⚠️ Agent not detected. Make sure QorePrint is running.'),
                      duration: const Duration(seconds: 2),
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
                  '1. Click "Download QorePrint Setup (.zip)" above.\n'
                  '2. Extract the folder and double-click "Install-QorePrint.bat" once.\n'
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
                                  agentPrinters.contains(configuredName))
                              ? configuredName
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
                                'None (Browser Default)',
                                style: TextStyle(
                                    fontSize: 13,
                                    color: colors.textSecondary),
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
                                'None (System Print Dialog Default)',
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
                      activeThumbColor: accentColor,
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
                      'Control when tickets and receipts print automatically',
                      style: TextStyle(fontSize: 12, color: colors.textSecondary),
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
            activeThumbColor: colors.primary,
            title: Text(
              'Auto-print KOT on POS Submit ("Send to Kitchen")',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            subtitle: Text(
              'Automatically sends ticket to kitchen printer when placing/sending orders from POS',
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
            onChanged: (val) =>
                printerService.setAutoPrintKotOnPosSubmit(val),
          ),

          const Divider(height: 16),

          // Trigger 2: Auto-print KOT on order accept
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: printerService.autoPrintKotOnAccept,
            activeThumbColor: colors.primary,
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
            activeThumbColor: colors.primary,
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
            activeThumbColor: colors.primary,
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
}
