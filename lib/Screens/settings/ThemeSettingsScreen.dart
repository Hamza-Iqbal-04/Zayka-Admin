import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/core/dashboard_theme_service.dart';
// UserScopeService

class ThemeSettingsScreen extends StatefulWidget {
  const ThemeSettingsScreen({super.key});

  @override
  State<ThemeSettingsScreen> createState() => _ThemeSettingsScreenState();
}

class _ThemeSettingsScreenState extends State<ThemeSettingsScreen> {
  final TextEditingController _hexController = TextEditingController();

  final List<Color> _presetColors = [
    const Color(0xFF4A148C), // Default Deep Purple (Qore Admin default)
    const Color(0xFF8AB4F8),
    Colors.deepOrange,
    Colors.orange,
    Colors.amber,
    Colors.yellow,
    Colors.lightGreen,
    Colors.green,
    Colors.teal,
    Colors.cyan,
    Colors.blue,
    Colors.indigo,
    Colors.purple,
    Colors.pink,
    Colors.red,
    Colors.brown,
    Colors.blueGrey,
    Colors.black,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final currentPrimary = context.read<DashboardThemeService>().primaryColor;
      _hexController.text =
          currentPrimary.value.toRadixString(16).padLeft(8, '0').toUpperCase();
    });
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  void _applyHexColor() {
    String hexString = _hexController.text.trim();
    if (hexString.startsWith('#')) hexString = hexString.substring(1);

    // Default opacity if not provided
    if (hexString.length == 6) {
      hexString = 'FF$hexString';
    }

    if (hexString.length != 8) {
      _showError('Invalid Hex Code. Use Format #RRGGBB or #AARRGGBB.');
      return;
    }

    final int? hexInt = int.tryParse(hexString, radix: 16);
    if (hexInt == null) {
      _showError('Invalid Hex Code format.');
      return;
    }

    final themeService = context.read<DashboardThemeService>();
    final newColor = Color(hexInt);
    themeService.setPrimaryColor(newColor);

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Custom App Theme Applied!'),
        backgroundColor: Colors.green,
      ),
    );
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: Colors.red),
    );
  }

  @override
  Widget build(BuildContext context) {
    final themeService = context.watch<DashboardThemeService>();
    final primaryColor = themeService.primaryColor;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder = isDark
        ? const Color(0xFF3C4043).withOpacity(0.15)
        : Colors.black.withOpacity(0.06);

    // ✅ SizedBox.expand forces the view to take full height, preventing AnimatedSwitcher from centering it vertically!
    return SizedBox.expand(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildInfoTitle('App Brand Color', primaryColor),
            const SizedBox(height: 12),
            Text(
              'The brand color drives all interactive elements, toggles, buttons, and system highlights. Select from standard Material presets or provide a custom hex code.',
              style: TextStyle(
                fontSize: 14,
                color: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.color
                    ?.withOpacity(0.7),
                height: 1.5,
              ),
            ),
            const SizedBox(height: 40),

            // ── Custom Hex & Active Display Section ──
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Left Section: Active Color Display
                Expanded(
                  flex: 2,
                  child: Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: innerBoxBg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Currently Active',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 11,
                            letterSpacing: 1.2,
                            color: Theme.of(context).hintColor,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Row(
                          children: [
                            Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: primaryColor,
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
                                    width: 4),
                                boxShadow: [
                                  BoxShadow(
                                    color: primaryColor.withOpacity(0.4),
                                    blurRadius: 16,
                                    offset: const Offset(0, 6),
                                  )
                                ],
                              ),
                            ),
                            const SizedBox(width: 20),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '#${primaryColor.value.toRadixString(16).padLeft(8, '0').toUpperCase().substring(2)}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 22,
                                      letterSpacing: -0.5),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'System Primary',
                                  style: TextStyle(
                                    color: Theme.of(context).hintColor,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 24),

                // Right Section: Custom Input Box
                Expanded(
                  flex: 3,
                  child: Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: innerBoxBg,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Custom Hex Code',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 11,
                            letterSpacing: 1.2,
                            color: Theme.of(context).hintColor,
                          ),
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _hexController,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 16),
                                decoration: InputDecoration(
                                  labelText: 'Hex Code',
                                  hintText: 'e.g. 4A148C',
                                  prefixText: '# ',
                                  filled: true,
                                  fillColor: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(color: glassBorder),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(color: glassBorder),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: BorderSide(
                                        color: primaryColor, width: 2),
                                  ),
                                ),
                                onSubmitted: (_) => _applyHexColor(),
                              ),
                            ),
                            const SizedBox(width: 16),
                            ElevatedButton(
                              onPressed: _applyHexColor,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: primaryColor,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 28, vertical: 20),
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12)),
                                elevation: 0,
                              ),
                              child: const Text('Apply',
                                  style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 48),
            Divider(color: glassBorder),
            const SizedBox(height: 32),

            // ── Presets Section ──
            Text(
              'Material Color Presets',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 16,
                letterSpacing: -0.5,
                color: Theme.of(context).textTheme.bodyLarge?.color,
              ),
            ),
            const SizedBox(height: 24),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              children: _presetColors.map((color) {
                final isSelected = primaryColor.value == color.value;
                return GestureDetector(
                  onTap: () {
                    themeService.setPrimaryColor(color);
                    _hexController.text = color.value
                        .toRadixString(16)
                        .padLeft(8, '0')
                        .toUpperCase()
                        .substring(2);
                  },
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: isSelected ? 56 : 48,
                    height: isSelected ? 56 : 48,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isSelected
                            ? Theme.of(context).brightness == Brightness.dark ? const Color(0xFF303134) : Colors.white
                            : glassBorder,
                        width: isSelected ? 4 : 1,
                      ),
                      boxShadow: [
                        if (isSelected)
                          BoxShadow(
                            color: color.withOpacity(0.5),
                            blurRadius: 12,
                            spreadRadius: 2,
                          ),
                      ],
                    ),
                    child: isSelected
                        ? const Icon(Icons.check, color: Colors.white, size: 24)
                        : null,
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoTitle(String title, Color activeColor) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: activeColor.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(Icons.palette, color: activeColor, size: 22),
        ),
        const SizedBox(width: 14),
        Text(
          title,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.5,
            color: Theme.of(context).textTheme.bodyLarge?.color,
          ),
        ),
      ],
    );
  }
}
