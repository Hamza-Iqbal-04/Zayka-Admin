import 'package:flutter/material.dart';

class KitchenLoadCard extends StatefulWidget {
  final int preparationTime;
  final ValueChanged<int> onPreparationTimeChanged;
  final bool isUpdatingPrepTime;
  final bool rushModeOverride;
  final ValueChanged<bool> onRushModeChanged;
  final bool isTogglingRushMode;
  final List<Map<String, dynamic>> throttleRules;
  final VoidCallback onAddRule;
  final ValueChanged<int> onDeleteRule;
  final ValueChanged<int> onEditRule;

  const KitchenLoadCard({
    super.key,
    required this.preparationTime,
    required this.onPreparationTimeChanged,
    required this.isUpdatingPrepTime,
    required this.rushModeOverride,
    required this.onRushModeChanged,
    this.isTogglingRushMode = false,
    required this.throttleRules,
    required this.onAddRule,
    required this.onDeleteRule,
    required this.onEditRule,
  });

  @override
  State<KitchenLoadCard> createState() => _KitchenLoadCardState();
}

class _KitchenLoadCardState extends State<KitchenLoadCard> {
  late int _localPrepTime;

  @override
  void initState() {
    super.initState();
    _localPrepTime = widget.preparationTime;
  }

  @override
  void didUpdateWidget(KitchenLoadCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.preparationTime != widget.preparationTime &&
        !widget.isUpdatingPrepTime) {
      _localPrepTime = widget.preparationTime;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final isDark = theme.brightness == Brightness.dark;

    final Color cardBg = isDark ? const Color(0xFF303134) : Colors.white;
    final Color innerBoxBg =
        isDark ? const Color(0xFF202124) : const Color(0xFFF9FAFB);
    final Color glassBorder =
        isDark ? const Color(0xFF303134) : Colors.black.withOpacity(0.06);
    final List<BoxShadow> premiumShadow = [
      BoxShadow(
        color: isDark
            ? Colors.black.withOpacity(0.4)
            : Colors.black.withOpacity(0.06),
        blurRadius: 32,
        spreadRadius: -4,
        offset: const Offset(0, 12),
      )
    ];

    final textTheme = theme.textTheme;
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: glassBorder),
        boxShadow: premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: primary.withOpacity(isDark ? 0.2 : 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.local_fire_department,
                      color: primary,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Text(
                    'Kitchen Load',
                    style: textTheme.titleMedium?.copyWith(
                      color: theme.textTheme.bodyLarge?.color,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: primary.withOpacity(isDark ? 0.2 : 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: primary.withOpacity(0.2)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'LIVE SYNC ON',
                      style: textTheme.labelSmall?.copyWith(
                        color: primary,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 32),
          // Preparation Buffer
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Preparation Buffer',
                        style: textTheme.labelSmall?.copyWith(
                          color: theme.hintColor,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Extra time per order',
                        style: textTheme.bodySmall?.copyWith(
                          color: theme.hintColor.withOpacity(0.7),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  RichText(
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text:
                              '+${widget.isUpdatingPrepTime ? widget.preparationTime : _localPrepTime}',
                          style: textTheme.headlineSmall?.copyWith(
                            color: primary,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        TextSpan(
                          text: ' min',
                          style: textTheme.labelSmall?.copyWith(
                            color: theme.hintColor,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: primary.withOpacity(0.4),
                  inactiveTrackColor: glassBorder,
                  thumbColor: primary,
                  overlayColor: primary.withOpacity(0.2),
                  trackHeight: 2,
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 8),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 16),
                ),
                child: Slider(
                  value: _localPrepTime.toDouble().clamp(0, 60),
                  min: 0,
                  max: 60,
                  onChanged: (v) {
                    setState(() {
                      _localPrepTime = v.round();
                    });
                  },
                  onChangeEnd: (v) {
                    widget.onPreparationTimeChanged(v.round());
                  },
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('0m',
                      style: textTheme.labelSmall?.copyWith(
                          color: theme.hintColor, fontWeight: FontWeight.w900)),
                  Text('30m',
                      style: textTheme.labelSmall?.copyWith(
                          color: theme.hintColor, fontWeight: FontWeight.w900)),
                  Text('60m',
                      style: textTheme.labelSmall?.copyWith(
                          color: theme.hintColor, fontWeight: FontWeight.w900)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 32),
          // Auto-Throttle Rules
          Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Text(
                          'AUTO-THROTTLE RULES',
                          style: textTheme.labelSmall?.copyWith(
                            color: theme.hintColor,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1.2,
                          ),
                        ),
                        if (widget.throttleRules.isNotEmpty)
                          Container(
                            margin: const EdgeInsets.only(left: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: primary.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${widget.throttleRules.length}',
                              style: textTheme.labelSmall?.copyWith(
                                color: primary,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    TextButton(
                      onPressed: widget.onAddRule,
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        'Add Rule',
                        style: textTheme.labelSmall?.copyWith(
                          color: primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (widget.throttleRules.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'No auto-throttle rules set. Add your first rule.',
                      style: textTheme.bodySmall?.copyWith(color: theme.hintColor),
                    ),
                  )
                else
                  ...widget.throttleRules.asMap().entries.map((entry) {
                  final index = entry.key;
                  final rule = entry.value;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: innerBoxBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: glassBorder),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Text(
                                'If orders > ',
                                style: textTheme.labelSmall
                                    ?.copyWith(color: theme.hintColor),
                              ),
                              Text(
                                '${rule['orderCount']}',
                                style: textTheme.labelSmall?.copyWith(
                                    color: theme.textTheme.bodyLarge?.color,
                                    fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(width: 8),
                              Icon(Icons.arrow_forward,
                                  color: theme.hintColor, size: 10),
                              const SizedBox(width: 8),
                              Text(
                                '+${rule['extraTime']} min',
                                style: textTheme.labelSmall?.copyWith(
                                    color: primary,
                                    fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              GestureDetector(
                                onTap: () => widget.onEditRule(index),
                                child: Icon(Icons.edit,
                                    color: theme.hintColor, size: 14),
                              ),
                              const SizedBox(width: 12),
                              GestureDetector(
                                onTap: () => widget.onDeleteRule(index),
                                child: Icon(Icons.close,
                                    color: theme.hintColor, size: 14),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              ],
            ),
          ),
          const SizedBox(height: 24),
          // Rush Mode Override
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: innerBoxBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: glassBorder),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Rush Mode Override',
                      style: textTheme.titleSmall?.copyWith(
                        color: theme.textTheme.bodyLarge?.color,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Increases delivery ETA globally',
                      style: textTheme.labelSmall?.copyWith(
                        color: theme.hintColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                widget.isTogglingRushMode
                    ? SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: primary,
                        ),
                      )
                    : Switch(
                        value: widget.rushModeOverride,
                        onChanged: widget.onRushModeChanged,
                        activeColor: primary,
                        activeTrackColor: primary.withOpacity(0.2),
                        inactiveTrackColor: theme.brightness == Brightness.dark ? Colors.white10 : Colors.grey[200],
                        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
                      ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
