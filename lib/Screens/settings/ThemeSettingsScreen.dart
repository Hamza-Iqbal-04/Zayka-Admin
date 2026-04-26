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
      padding: const EdgeInsets.all(24.0),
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
          const SizedBox(height: 32),
          
          Text(
            'Currently Active Color',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: primaryColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: Theme.of(context).dividerColor),
                  boxShadow: [
                    BoxShadow(
                      color: primaryColor.withOpacity(0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 4),
                    )
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'HEX: #${primaryColor.value.toRadixString(16).padLeft(8, '0').toUpperCase()}',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                  ),
                  Text(
                    'Applied globally',
                    style: TextStyle(
                      color: Theme.of(context).textTheme.bodySmall?.color,
                    ),
                  ),
                ],
              ),
            ],
          ),

          const SizedBox(height: 48),

          Text(
            'Material Presets',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: _presetColors.map((color) {
              final isSelected = primaryColor.value == color.value;
              return GestureDetector(
                onTap: () {
                  themeService.setPrimaryColor(color);
                  _hexController.text =
                      color.value.toRadixString(16).padLeft(8, '0').toUpperCase();
                },
                child: Container(
                  width: 50,
                  height: 50,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isSelected ? Colors.white : Colors.transparent,
                      width: 2,
                    ),
                    boxShadow: [
                      if (isSelected)
                        BoxShadow(
                          color: color.withOpacity(0.6),
                          blurRadius: 10,
                          spreadRadius: 2,
                        ),
                    ],
                  ),
                  child: isSelected 
                      ? const Icon(Icons.check, color: Colors.white) 
                      : null,
                ),
              );
            }).toList(),
          ),

          const SizedBox(height: 48),

          Text(
            'Custom Hex Code',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              SizedBox(
                width: 200,
                child: TextField(
                  controller: _hexController,
                  decoration: const InputDecoration(
                    labelText: 'Hex Code',
                    hintText: 'e.g. FF4A148C',
                    prefixText: '# ',
                  ),
                  onSubmitted: (_) => _applyHexColor(),
                ),
              ),
              const SizedBox(width: 16),
              ElevatedButton.icon(
                onPressed: _applyHexColor,
                icon: const Icon(Icons.color_lens),
                label: const Text('Apply Custom Color'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                ),
              ),
            ],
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
