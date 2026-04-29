import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../services/DashboardThemeService.dart';
import '../../main.dart'; // UserScopeService

class ThemeSettingsScreen extends StatefulWidget {
  const ThemeSettingsScreen({super.key});

  @override
  State<ThemeSettingsScreen> createState() => _ThemeSettingsScreenState();
}

class _ThemeSettingsScreenState extends State<ThemeSettingsScreen> {
  final TextEditingController _hexController = TextEditingController();

  final List<Color> _presetColors = [
    const Color(0xFF4A148C), // Default Deep Purple (Qore Admin default)
    Colors.deepPurple,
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

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(32, 0, 32, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(32),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Theme.of(context).dividerColor),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.04),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildInfoTitle('App Brand Color', primaryColor),
                const SizedBox(height: 16),
                Text(
                  'The brand color drives all interactive elements, toggles, buttons, and system highlights. Select from standard Material presets or provide a custom hex code.',
                  style: TextStyle(
                    color: Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.7),
                  ),
                ),
                const SizedBox(height: 40),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Left Section: Active Color Display
                    Expanded(
                      flex: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Currently Active Color',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.1,
                              color: Theme.of(context).hintColor,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Container(
                                width: 80,
                                height: 80,
                                decoration: BoxDecoration(
                                  color: primaryColor,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 4),
                                  boxShadow: [
                                    BoxShadow(
                                      color: primaryColor.withOpacity(0.3),
                                      blurRadius: 12,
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
                                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 24, letterSpacing: -0.5),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'System Primary Brand',
                                    style: TextStyle(
                                      color: Theme.of(context).hintColor,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 48),
                    // Right Section: Hex Input
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Custom Hex Code',
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.1,
                              color: Theme.of(context).hintColor,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _hexController,
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                                  decoration: InputDecoration(
                                    labelText: 'Hex Code',
                                    hintText: 'e.g. 4A148C',
                                    prefixText: '# ',
                                    filled: true,
                                    fillColor: Theme.of(context).brightness == Brightness.dark 
                                        ? Colors.white.withOpacity(0.05) 
                                        : Colors.grey[50],
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(12),
                                      borderSide: BorderSide(color: Theme.of(context).dividerColor),
                                    ),
                                  ),
                                  onSubmitted: (_) => _applyHexColor(),
                                ),
                              ),
                              const SizedBox(width: 12),
                              ElevatedButton(
                                onPressed: _applyHexColor,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: primaryColor,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                  elevation: 0,
                                ),
                                child: const Text('Apply', style: TextStyle(fontWeight: FontWeight.bold)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 48),
                const Divider(),
                const SizedBox(height: 40),
                Text(
                  'Material Color Presets',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.1,
                    color: Theme.of(context).hintColor,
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
                        _hexController.text =
                            color.value.toRadixString(16).padLeft(8, '0').toUpperCase().substring(2);
                      },
                      child: Container(
                        width: 54,
                        height: 54,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isSelected ? Colors.white : Theme.of(context).dividerColor,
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
        ],
      ),
    );
  }

  Widget _buildInfoTitle(String title, Color activeColor) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: activeColor.withOpacity(0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.palette, color: activeColor, size: 24),
        ),
        const SizedBox(width: 12),
        Text(
          title,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}
