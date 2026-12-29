import 'package:flutter/material.dart';

import '../../models/custom_theme.dart';
import '../../models/layout.dart';
import '../../settings/settings_store.dart';

/// In-app GUI custom theme editor supporting unlimited user themes with live
/// keyboard swatch preview, color slot picker, corner radius, elevation, opacity, and font scale.
class ThemeEditorPage extends StatefulWidget {
  final BoximeSettingsStore store;
  final CustomThemeSpec initial;
  final bool isNew;

  const ThemeEditorPage({
    super.key,
    required this.store,
    required this.initial,
    required this.isNew,
  });

  @override
  State<ThemeEditorPage> createState() => _ThemeEditorPageState();
}

class _ThemeEditorPageState extends State<ThemeEditorPage> {
  late CustomThemeSpec _draft;
  late TextEditingController _nameController;

  static const _swatches = <int>[
    0xFF0A0A0A, 0xFF171A20, 0xFF1F242D, 0xFF2B3039, 0xFF3A4250, 0xFF505A6B,
    0xFFE5DED3, 0xFFF2EADE, 0xFFFFFBF3, 0xFFDCDCDC, 0xFFFFFFFF, 0xFF1A1A1A,
    0xFFD97724, 0xFF2B6CF6, 0xFF3179F7, 0xFF10B981, 0xFF0EA5E9, 0xFF8B5CF6,
    0xFFEC4899, 0xFFEF4444, 0xFFF59E0B, 0xFF14B8A6, 0xFF6366F1, 0xFF64748B,
  ];

  @override
  void initState() {
    super.initState();
    _draft = widget.initial;
    _nameController = TextEditingController(text: _draft.name);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _save({bool activate = true}) {
    final cleanName = _nameController.text.trim().isEmpty ? '自定义主题' : _nameController.text.trim();
    final saved = _draft.copyWith(name: cleanName);
    widget.store.update((cur) {
      final list = List<CustomThemeSpec>.from(cur.customThemes);
      final idx = list.indexWhere((t) => t.id == saved.id);
      if (idx >= 0) {
        list[idx] = saved;
      } else {
        list.add(saved);
      }
      return cur.copyWith(
        customThemes: list,
        selectedThemeId: activate ? saved.id : cur.selectedThemeId,
      );
    });
    Navigator.of(context).pop();
  }

  Future<void> _editColor(String title, int currentColor, ValueChanged<int> onApply) async {
    var selected = currentColor;
    var r = ((selected >> 16) & 0xFF).toDouble();
    var g = ((selected >> 8) & 0xFF).toDouble();
    var b = (selected & 0xFF).toDouble();
    final hexCtrl = TextEditingController(
      text: '#${(selected & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
    );

    void syncFromRgb() {
      selected = 0xFF000000 | (r.round() << 16) | (g.round() << 8) | b.round();
      hexCtrl.text = '#${(selected & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('选择$title'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  height: 44,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Color(selected),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.withValues(alpha: 0.4)),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: hexCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Hex 色值（如 #2B6CF6）',
                    isDense: true,
                  ),
                  onChanged: (v) {
                    final cleaned = v.trim().replaceFirst('#', '');
                    if (cleaned.length == 6) {
                      final parsed = int.tryParse(cleaned, radix: 16);
                      if (parsed != null) {
                        setDialogState(() {
                          selected = 0xFF000000 | parsed;
                          r = ((selected >> 16) & 0xFF).toDouble();
                          g = ((selected >> 8) & 0xFF).toDouble();
                          b = (selected & 0xFF).toDouble();
                        });
                      }
                    }
                  },
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in _swatches)
                      GestureDetector(
                        onTap: () => setDialogState(() {
                          selected = c;
                          r = ((c >> 16) & 0xFF).toDouble();
                          g = ((c >> 8) & 0xFF).toDouble();
                          b = (c & 0xFF).toDouble();
                          hexCtrl.text = '#${(c & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
                        }),
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: Color(c),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: selected == c ? Theme.of(ctx).colorScheme.primary : Colors.grey.shade400,
                              width: selected == c ? 2.5 : 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                _RgbSlider('R', r, Colors.red, (v) => setDialogState(() { r = v; syncFromRgb(); })),
                _RgbSlider('G', g, Colors.green, (v) => setDialogState(() { g = v; syncFromRgb(); })),
                _RgbSlider('B', b, Colors.blue, (v) => setDialogState(() { b = v; syncFromRgb(); })),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                onApply(selected);
                Navigator.pop(ctx);
              },
              child: const Text('应用'),
            ),
          ],
        ),
      ),
    );
    hexCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _draft.toPalette();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? '新建自定义主题' : '编辑自定义主题'),
        actions: [
          FilledButton(
            onPressed: _save,
            child: const Text('保存并应用'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _LiveMiniKeyboardPreview(palette: p, fontScale: _draft.fontScale),
          const SizedBox(height: 16),
          TextField(
            key: const Key('theme_name_input'),
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: '主题名称',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '配色方案',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                _ColorTile('键盘背景', _draft.keyboardBg, (c) => setState(() => _draft = _draft.copyWith(keyboardBg: c)), _editColor),
                _ColorTile('普通键帽', _draft.keyBg, (c) => setState(() => _draft = _draft.copyWith(keyBg: c)), _editColor),
                _ColorTile('功能键帽', _draft.functionKeyBg, (c) => setState(() => _draft = _draft.copyWith(functionKeyBg: c)), _editColor),
                _ColorTile('按键按下态', _draft.keyPressed, (c) => setState(() => _draft = _draft.copyWith(keyPressed: c)), _editColor),
                _ColorTile('主文字颜色', _draft.keyText, (c) => setState(() => _draft = _draft.copyWith(keyText: c)), _editColor),
                _ColorTile('提示/角标文字', _draft.hintText, (c) => setState(() => _draft = _draft.copyWith(hintText: c)), _editColor),
                _ColorTile('强调色（回车/高亮）', _draft.accent, (c) => setState(() => _draft = _draft.copyWith(accent: c)), _editColor),
                _ColorTile('强调键文字', _draft.accentText, (c) => setState(() => _draft = _draft.copyWith(accentText: c)), _editColor),
                _ColorTile('阴影/边框色', _draft.keyShadow, (c) => setState(() => _draft = _draft.copyWith(keyShadow: c)), _editColor),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '几何与质感',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Column(
                children: [
                  _MetricSlider(
                    '键帽圆角',
                    '${_draft.cornerRadiusDp.round()} dp',
                    _draft.cornerRadiusDp,
                    0,
                    24,
                    (v) => setState(() => _draft = _draft.copyWith(cornerRadiusDp: v)),
                  ),
                  _MetricSlider(
                    '键帽阴影高度',
                    '${_draft.elevationDp.toStringAsFixed(1)} dp',
                    _draft.elevationDp,
                    0,
                    4,
                    (v) => setState(() => _draft = _draft.copyWith(elevationDp: v)),
                  ),
                  _MetricSlider(
                    '键帽透明度',
                    '${(_draft.keyOpacity * 100).round()}%',
                    _draft.keyOpacity,
                    0.4,
                    1.0,
                    (v) => setState(() => _draft = _draft.copyWith(keyOpacity: v)),
                  ),
                  _MetricSlider(
                    '键帽字号缩放',
                    '${(_draft.fontScale * 100).round()}%',
                    _draft.fontScale,
                    0.8,
                    1.3,
                    (v) => setState(() => _draft = _draft.copyWith(fontScale: v)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ColorTile extends StatelessWidget {
  final String label;
  final int color;
  final ValueChanged<int> onPicked;
  final Future<void> Function(String, int, ValueChanged<int>) openPicker;

  const _ColorTile(this.label, this.color, this.onPicked, this.openPicker);

  @override
  Widget build(BuildContext context) {
    final hex = '#${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return ListTile(
      title: Text(label),
      subtitle: Text(hex),
      trailing: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: Color(color),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.grey.withValues(alpha: 0.5)),
        ),
      ),
      onTap: () => openPicker(label, color, onPicked),
    );
  }
}

class _RgbSlider extends StatelessWidget {
  final String label;
  final double value;
  final Color activeColor;
  final ValueChanged<double> onChanged;

  const _RgbSlider(this.label, this.value, this.activeColor, this.onChanged);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 18, child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700))),
        Expanded(
          child: Slider(
            value: value,
            min: 0,
            max: 255,
            activeColor: activeColor,
            onChanged: onChanged,
          ),
        ),
        SizedBox(width: 30, child: Text('${value.round()}')),
      ],
    );
  }
}

class _MetricSlider extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _MetricSlider(this.label, this.valueText, this.value, this.min, this.max, this.onChanged);

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const Spacer(),
            Text(valueText, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
          ],
        ),
        Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
      ],
    );
  }
}

class _LiveMiniKeyboardPreview extends StatelessWidget {
  final ThemePalette palette;
  final double fontScale;

  const _LiveMiniKeyboardPreview({required this.palette, required this.fontScale});

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.keyboardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              for (final (ch, alt) in const [
                ('q', '1'), ('w', '2'), ('e', '3'), ('r', '4'), ('t', '5'), ('y', '6'),
              ])
                Expanded(
                  child: Container(
                    height: 40,
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    decoration: BoxDecoration(
                      color: ch == 'e' ? p.keyPressed : p.keyBg,
                      borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                      boxShadow: p.elevationDp == 0
                          ? null
                          : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))],
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Positioned(
                          top: 2,
                          right: 4,
                          child: Text(alt, style: TextStyle(fontSize: 9, color: p.hintText)),
                        ),
                        Text(
                          ch,
                          style: TextStyle(
                            color: p.keyText,
                            fontSize: 17 * fontScale,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: Container(
                  height: 36,
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  decoration: BoxDecoration(
                    color: p.functionKeyBg,
                    borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                  ),
                  child: Center(
                    child: Text('中/英', style: TextStyle(color: p.keyText, fontSize: 13 * fontScale)),
                  ),
                ),
              ),
              Expanded(
                flex: 4,
                child: Container(
                  height: 36,
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  decoration: BoxDecoration(
                    color: p.keyBg,
                    borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                  ),
                  child: Center(
                    child: Text('空格', style: TextStyle(color: p.hintText, fontSize: 13 * fontScale)),
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Container(
                  height: 36,
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  decoration: BoxDecoration(
                    color: p.accent,
                    borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                  ),
                  child: Center(
                    child: Icon(Icons.keyboard_return_rounded, color: p.accentText, size: 18),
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
