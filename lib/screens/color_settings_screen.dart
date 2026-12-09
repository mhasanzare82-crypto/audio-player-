import 'package:flutter/material.dart';

import '../theme/app_color_palette.dart';

class ColorSettingsScreen extends StatefulWidget {
  const ColorSettingsScreen({
    super.key,
    required this.initialColors,
    required this.isDark,
    required this.themeId,
    required this.onColorsChanged,
  });

  final Map<String, int> initialColors;
  final bool isDark;
  final String themeId;
  final ValueChanged<Map<String, int>> onColorsChanged;

  @override
  State<ColorSettingsScreen> createState() => _ColorSettingsScreenState();
}

class _ColorSettingsScreenState extends State<ColorSettingsScreen> {
  late Map<String, int> _colors;
  late bool _isDark;

  @override
  void initState() {
    super.initState();
    _colors = Map<String, int>.from(widget.initialColors);
    _isDark = widget.isDark;
  }

  Color _currentColor(String id) =>
      AppColorPalette.color(_colors, _isDark, id, themeId: widget.themeId);

  void _updateColor(String id, HSVColor hsv) {
    final next = Map<String, int>.from(_colors)
      ..[AppColorPalette.storageKey(_isDark, id)] =
          hsv.toColor().withAlpha(255).toARGB32();
    setState(() => _colors = next);
    widget.onColorsChanged(Map<String, int>.from(next));
  }

  void _resetColor(String id) {
    final next = Map<String, int>.from(_colors)
      ..remove(AppColorPalette.storageKey(_isDark, id));
    setState(() => _colors = next);
    widget.onColorsChanged(Map<String, int>.from(next));
  }

  void _resetCurrentMode() {
    final next = Map<String, int>.from(_colors);
    for (final item in AppColorPalette.settings) {
      next.remove(AppColorPalette.storageKey(_isDark, item.id));
    }
    setState(() => _colors = next);
    widget.onColorsChanged(Map<String, int>.from(next));
  }

  void _resetEverything() {
    setState(() => _colors = <String, int>{});
    widget.onColorsChanged(<String, int>{});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = AppColorPalette.settings.map((e) => e.group).toSet();

    return Scaffold(
      appBar: AppBar(
        title: const Text('تنظیمات رنگ'),
        actions: [
          IconButton(
            tooltip: 'بازنشانی همه رنگ‌ها',
            onPressed: _resetEverything,
            icon: const Icon(Icons.restart_alt_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('روز'), icon: Icon(Icons.light_mode_outlined)),
              ButtonSegment(value: true, label: Text('شب'), icon: Icon(Icons.dark_mode_outlined)),
            ],
            selected: {_isDark},
            onSelectionChanged: (value) => setState(() => _isDark = value.first),
          ),
          const SizedBox(height: 8),
          Text(
            'رنگ‌های حالت ${_isDark ? 'شب' : 'روز'} را جداگانه تنظیم کن. تغییرات بلافاصله در برنامه اعمال و ذخیره می‌شوند.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          for (final group in groups)
            Card(
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                initiallyExpanded: true,
                title: Text(group, style: const TextStyle(fontWeight: FontWeight.w600)),
                children: [
                  for (final item in AppColorPalette.settings.where((e) => e.group == group))
                    _ColorControl(
                      key: ValueKey('${_isDark}_${item.id}'),
                      title: item.title,
                      color: _currentColor(item.id),
                      onChanged: (hsv) => _updateColor(item.id, hsv),
                      onReset: () => _resetColor(item.id),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _resetCurrentMode,
            icon: const Icon(Icons.restart_alt_rounded),
            label: Text('بازنشانی رنگ‌های حالت ${_isDark ? 'شب' : 'روز'}'),
          ),
        ],
      ),
    );
  }
}

class _ColorControl extends StatelessWidget {
  const _ColorControl({
    super.key,
    required this.title,
    required this.color,
    required this.onChanged,
    required this.onReset,
  });

  final String title;
  final Color color;
  final ValueChanged<HSVColor> onChanged;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final hsv = HSVColor.fromColor(color);
    return ExpansionTile(
      leading: CircleAvatar(
        radius: 15,
        backgroundColor: color,
        child: const Icon(Icons.color_lens_outlined, size: 15, color: Colors.white),
      ),
      title: Text(title),
      subtitle: Text('#${color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}'),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        _SliderRow(
          label: 'فام رنگ',
          value: hsv.hue,
          min: 0,
          max: 360,
          divisions: 360,
          onChanged: (value) => onChanged(hsv.withHue(value)),
        ),
        _SliderRow(
          label: 'اشباع',
          value: hsv.saturation,
          min: 0,
          max: 1,
          divisions: 100,
          onChanged: (value) => onChanged(hsv.withSaturation(value)),
        ),
        _SliderRow(
          label: 'روشنایی',
          value: hsv.value,
          min: 0,
          max: 1,
          divisions: 100,
          onChanged: (value) => onChanged(hsv.withValue(value)),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            onPressed: onReset,
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('رنگ پیش‌فرض'),
          ),
        ),
      ],
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 62, child: Text(label, style: Theme.of(context).textTheme.bodySmall)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
