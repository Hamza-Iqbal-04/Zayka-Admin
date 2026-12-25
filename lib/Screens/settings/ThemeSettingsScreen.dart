import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../Widgets/AppErrorDialog.dart';
import '../../services/core/dashboard_theme_service.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/responsive_helper.dart';
// UserScopeService

class ThemeSettingsScreen extends StatefulWidget {
  const ThemeSettingsScreen({super.key});

  @override
  State<ThemeSettingsScreen> createState() => _ThemeSettingsScreenState();
}

class _ThemeSettingsScreenState extends State<ThemeSettingsScreen> {
  final TextEditingController _hexController = TextEditingController();

  final List<Color> _presetColors = [
    AppThemeColors.defaultPrimary, // Default Brand Red (Chowking)
    const Color(0xFF4A148C), // Deep Purple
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
      _hexController.text = currentPrimary.value
          .toRadixString(16)
          .padLeft(8, '0')
          .toUpperCase()
          .substring(2);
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
    if (!mounted) return;
    showAppErrorDialog(context, Exception(message));
  }

  @override
  Widget build(BuildContext context) {
    final themeService = context.watch<DashboardThemeService>();
    final primaryColor = themeService.primaryColor;
    final colors = context.appColors;
    final Color innerBoxBg = colors.surfaceSubtle;
    final Color glassBorder = colors.border;
    final isNarrow = MediaQuery.sizeOf(context).width < 760;
    final pagePadding = isNarrow ? 16.0 : 32.0;

    // ✅ SizedBox.expand forces the view to take full height, preventing AnimatedSwitcher from centering it vertically!
    return SizedBox.expand(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(pagePadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildDisplaySizeSection(
              themeService: themeService,
              colors: colors,
              primaryColor: primaryColor,
            ),
            const SizedBox(height: 40),
            Divider(color: glassBorder),
            const SizedBox(height: 32),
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
                    ?.withValues(alpha: 0.7),
                height: 1.5,
              ),
            ),
            const SizedBox(height: 40),

            // ── Custom Hex & Active Display Section ──
            LayoutBuilder(
              builder: (context, constraints) {
                final isStacked = constraints.maxWidth < 840;

                final activeDisplayWidget = Container(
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
                              border:
                                  Border.all(color: colors.surface, width: 4),
                              boxShadow: [
                                BoxShadow(
                                  color: primaryColor.withValues(alpha: 0.4),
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
                );

                final customInputWidget = Container(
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
                                fillColor: colors.surface,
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
                );

                if (isStacked) {
                  return Column(
                    children: [
                      activeDisplayWidget,
                      const SizedBox(height: 20),
                      customInputWidget,
                    ],
                  );
                }

                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: activeDisplayWidget),
                    const SizedBox(width: 24),
                    Expanded(flex: 3, child: customInputWidget),
                  ],
                );
              },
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
                        color: isSelected ? colors.surface : glassBorder,
                        width: isSelected ? 4 : 1,
                      ),
                      boxShadow: [
                        if (isSelected)
                          BoxShadow(
                            color: color.withValues(alpha: 0.5),
                            blurRadius: 12,
                            spreadRadius: 2,
                          ),
                      ],
                    ),
                    child: isSelected
                        ? Icon(Icons.check,
                            color: AppThemeColors.readableOn(color), size: 24)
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
            color: activeColor.withValues(alpha: 0.1),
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

  Widget _buildDisplaySizeSection({
    required DashboardThemeService themeService,
    required AppThemeColors colors,
    required Color primaryColor,
  }) {
    final viewportScope = DisplayViewportScope.maybeOf(context);
    final isAuto = themeService.isAutoDisplayScale;
    final effectiveUiScale = viewportScope?.uiScale ?? themeService.uiScale;
    final effectiveTextScale =
        viewportScope?.textScale ?? themeService.textScale;
    final viewportSize =
        viewportScope?.viewportSize ?? MediaQuery.sizeOf(context);
    final detectedDisplay = ResponsiveHelper.displayLabelForSize(viewportSize);

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: colors.surfaceSubtle,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: primaryColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.display_settings_rounded,
                  color: primaryColor,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Display Size',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        color: Theme.of(context).textTheme.bodyLarge?.color,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Adjust this browser without changing other devices.',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: colors.border),
                      ),
                      child: Text(
                        'Detected: $detectedDisplay',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              OutlinedButton.icon(
                onPressed: themeService.resetDisplayPreferences,
                icon: const Icon(Icons.restart_alt_rounded),
                label: const Text('Reset'),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.border),
            ),
            child: SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: isAuto,
              onChanged: themeService.setAutoDisplayScale,
              activeColor: primaryColor,
              title: Text(
                'Auto display size',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w900,
                ),
              ),
              subtitle: Text(
                'Automatically chooses a comfortable size for phones, tablets, touch laptops, and desktops.',
                style: TextStyle(color: colors.textSecondary, height: 1.35),
              ),
              secondary: Icon(
                Icons.auto_awesome_rounded,
                color: isAuto ? primaryColor : colors.textMuted,
              ),
            ),
          ),
          const SizedBox(height: 20),
          _buildScaleSliderRow(
            title: 'Screen size',
            subtitle: isAuto
                ? 'Auto is active. Your manual screen size is preserved.'
                : 'Drag to scale panels, buttons, spacing, and controls.',
            value: themeService.uiScale,
            effectiveValue: effectiveUiScale,
            enabled: !isAuto,
            onChanged: themeService.setUiScale,
            primaryColor: primaryColor,
            colors: colors,
          ),
          const SizedBox(height: 20),
          _buildScaleSliderRow(
            title: 'Text Size',
            subtitle: isAuto
                ? 'Auto is active. Your manual text size is preserved.'
                : 'Drag to scale readable text across screens and dialogs.',
            value: themeService.textScale,
            effectiveValue: effectiveTextScale,
            enabled: !isAuto,
            onChanged: themeService.setTextScale,
            primaryColor: primaryColor,
            colors: colors,
          ),
          const SizedBox(height: 24),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: colors.border),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 12,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Preview',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Dashboard cards, dialogs, POS, and tables update live.',
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: primaryColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: primaryColor.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.check_circle_rounded,
                        color: primaryColor,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isAuto
                            ? 'Auto active: ${_formatScale(effectiveUiScale)} screen / '
                                '${_formatScale(effectiveTextScale)} text'
                            : '${_formatScale(themeService.uiScale)} screen / '
                                '${_formatScale(themeService.textScale)} text',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.border),
                  ),
                  child: Text(
                    isAuto
                        ? 'Manual saved: ${_formatScale(themeService.uiScale)} screen / '
                            '${_formatScale(themeService.textScale)} text'
                        : 'Manual mode',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScaleSliderRow({
    required String title,
    required String subtitle,
    required double value,
    required double effectiveValue,
    required bool enabled,
    required ValueChanged<double> onChanged,
    required Color primaryColor,
    required AppThemeColors colors,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w900,
            fontSize: 15,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: TextStyle(color: colors.textSecondary, height: 1.35),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: colors.border),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Text(
                    '50%',
                    style: TextStyle(
                      color: colors.textMuted,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: primaryColor,
                        inactiveTrackColor:
                            primaryColor.withValues(alpha: 0.16),
                        thumbColor: primaryColor,
                        overlayColor: primaryColor.withValues(alpha: 0.14),
                        disabledActiveTrackColor:
                            colors.textMuted.withValues(alpha: 0.22),
                        disabledInactiveTrackColor:
                            colors.textMuted.withValues(alpha: 0.12),
                        disabledThumbColor: colors.textMuted,
                        showValueIndicator: ShowValueIndicator.always,
                      ),
                      child: Slider(
                        min: DashboardThemeService.minUiScale,
                        max: DashboardThemeService.maxUiScale,
                        divisions: 30,
                        value: value
                            .clamp(
                              DashboardThemeService.minUiScale,
                              DashboardThemeService.maxUiScale,
                            )
                            .toDouble(),
                        label: _formatScale(value),
                        onChanged: enabled ? onChanged : null,
                      ),
                    ),
                  ),
                  Text(
                    '200%',
                    style: TextStyle(
                      color: colors.textMuted,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    enabled ? 'Selected' : 'Manual saved',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    enabled
                        ? _formatScale(value)
                        : 'saved ${_formatScale(value)} • active ${_formatScale(effectiveValue)}',
                    style: TextStyle(
                      color:
                          enabled ? colors.textPrimary : colors.textSecondary,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _formatScale(double scale) => '${(scale * 100).round()}%';
}
