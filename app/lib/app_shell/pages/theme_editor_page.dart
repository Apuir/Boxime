import 'package:flutter/material.dart';

import '../../models/custom_theme.dart';
import '../../models/layout.dart';
import '../../settings/settings_store.dart';

/// Custom theme editor with a pinned live interactive keyboard preview at the
/// top (supporting both 26-key and T9 views) while controls scroll underneath.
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
  bool _previewT9 = false;
  String? _pressedKey;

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
          title: Text(title),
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
                    labelText: 'Hex',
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
              child: const Text('确定'),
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
        title: Text(widget.isNew ? '新建主题' : '编辑主题'),
        actions: [
          FilledButton(
            onPressed: _save,
            child: const Text('保存'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Column(
              children: [
                Row(
                  children: [
                    Text(
                      '实时预览',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    SegmentedButton<bool>(
                      key: const Key('theme_preview_layout_toggle'),
                      style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: false, label: Text('26 键')),
                        ButtonSegment(value: true, label: Text('九键')),
                      ],
                      selected: {_previewT9},
                      onSelectionChanged: (v) => setState(() => _previewT9 = v.first),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _PinnedLiveKeyboardPreview(
                  palette: p,
                  fontScale: _draft.fontScale,
                  isT9: _previewT9,
                  pressedKey: _pressedKey,
                  onPressChanged: (k) => setState(() => _pressedKey = k),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                TextField(
                  key: const Key('theme_name_input'),
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: '主题名称',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '配色',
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
                      _ColorTile('按下状态', _draft.keyPressed, (c) => setState(() => _draft = _draft.copyWith(keyPressed: c)), _editColor),
                      _ColorTile('主文字', _draft.keyText, (c) => setState(() => _draft = _draft.copyWith(keyText: c)), _editColor),
                      _ColorTile('角标文字', _draft.hintText, (c) => setState(() => _draft = _draft.copyWith(hintText: c)), _editColor),
                      _ColorTile('强调色', _draft.accent, (c) => setState(() => _draft = _draft.copyWith(accent: c)), _editColor),
                      _ColorTile('强调文字', _draft.accentText, (c) => setState(() => _draft = _draft.copyWith(accentText: c)), _editColor),
                      _ColorTile('阴影边框', _draft.keyShadow, (c) => setState(() => _draft = _draft.copyWith(keyShadow: c)), _editColor),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  '形态',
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
                          '圆角',
                          '${_draft.cornerRadiusDp.round()} dp',
                          _draft.cornerRadiusDp,
                          0,
                          24,
                          (v) => setState(() => _draft = _draft.copyWith(cornerRadiusDp: v)),
                        ),
                        _MetricSlider(
                          '阴影',
                          '${_draft.elevationDp.toStringAsFixed(1)} dp',
                          _draft.elevationDp,
                          0,
                          4,
                          (v) => setState(() => _draft = _draft.copyWith(elevationDp: v)),
                        ),
                        _MetricSlider(
                          '键帽不透明度',
                          '${(_draft.keyOpacity * 100).round()}%',
                          _draft.keyOpacity,
                          0.4,
                          1.0,
                          (v) => setState(() => _draft = _draft.copyWith(keyOpacity: v)),
                        ),
                        _MetricSlider(
                          '字号缩放',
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
          ),
        ],
      ),
    );
  }
}

class _PinnedLiveKeyboardPreview extends StatelessWidget {
  final ThemePalette palette;
  final double fontScale;
  final bool isT9;
  final String? pressedKey;
  final ValueChanged<String?> onPressChanged;

  const _PinnedLiveKeyboardPreview({
    required this.palette,
    required this.fontScale,
    required this.isT9,
    required this.pressedKey,
    required this.onPressChanged,
  });

  Widget _keyCap({
    required String id,
    required Widget child,
    Color? baseBg,
    int flex = 10,
    double height = 34,
  }) {
    final p = palette;
    final pressed = pressedKey == id;
    return Expanded(
      flex: flex,
      child: GestureDetector(
        onTapDown: (_) => onPressChanged(id),
        onTapUp: (_) => onPressChanged(null),
        onTapCancel: () => onPressChanged(null),
        child: Container(
          height: height,
          margin: const EdgeInsets.symmetric(horizontal: 1.8, vertical: 2),
          decoration: BoxDecoration(
            color: pressed ? p.keyPressed : (baseBg ?? p.keyBg),
            borderRadius: BorderRadius.circular(p.cornerRadiusDp.clamp(0.0, 14.0)),
            boxShadow: p.elevationDp == 0
                ? null
                : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp * 0.75))],
          ),
          child: Center(child: child),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      key: const Key('theme_editor_live_preview'),
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      decoration: BoxDecoration(
        color: p.keyboardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Candidate strip preview
          SizedBox(
            height: 26,
            child: Row(
              children: [
                for (final (i, word) in const ['纸箱', '输入法', '主题', '预览'].indexed)
                  Container(
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: i == 0 ? p.keyBg : p.functionKeyBg.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      word,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400,
                        color: i == 0 ? p.accent : p.keyText,
                      ),
                    ),
                  ),
                const Spacer(),
                Icon(Icons.expand_more_rounded, size: 17, color: p.hintText),
              ],
            ),
          ),
          const SizedBox(height: 4),
          if (isT9) _buildT9Grid(p) else _buildQwertyGrid(p),
        ],
      ),
    );
  }

  Widget _buildQwertyGrid(ThemePalette p) {
    Widget letterKey(String ch, String alt) {
      return _keyCap(
        id: ch,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: 1,
              right: 3,
              child: Text(alt, style: TextStyle(fontSize: 8, color: p.hintText)),
            ),
            Text(
              ch,
              style: TextStyle(
                color: p.keyText,
                fontSize: 14 * fontScale,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (final (ch, alt) in const [
              ('q', '1'), ('w', '2'), ('e', '3'), ('r', '4'), ('t', '5'),
              ('y', '6'), ('u', '7'), ('i', '8'), ('o', '9'), ('p', '0'),
            ])
              letterKey(ch, alt),
          ],
        ),
        Row(
          children: [
            const Spacer(flex: 5),
            for (final (ch, alt) in const [
              ('a', '!'), ('s', '@'), ('d', '#'), ('f', r'$'), ('g', '%'),
              ('h', '&'), ('j', '*'), ('k', '('), ('l', ')'),
            ])
              letterKey(ch, alt),
            const Spacer(flex: 5),
          ],
        ),
        Row(
          children: [
            _keyCap(
              id: 'shift',
              flex: 15,
              baseBg: p.functionKeyBg,
              child: Icon(Icons.keyboard_arrow_up_rounded, size: 17, color: p.keyText),
            ),
            for (final (ch, alt) in const [
              ('z', "'"), ('x', '/'), ('c', '-'), ('v', '_'), ('b', ':'), ('n', ';'), ('m', '?'),
            ])
              letterKey(ch, alt),
            _keyCap(
              id: 'bs',
              flex: 15,
              baseBg: p.functionKeyBg,
              child: Icon(Icons.backspace_outlined, size: 15, color: p.keyText),
            ),
          ],
        ),
        Row(
          children: [
            _keyCap(
              id: '123',
              flex: 15,
              baseBg: p.functionKeyBg,
              child: Text('123', style: TextStyle(fontSize: 11 * fontScale, color: p.keyText)),
            ),
            _keyCap(
              id: 'lang',
              flex: 15,
              baseBg: p.functionKeyBg,
              child: Text('中/英', style: TextStyle(fontSize: 11 * fontScale, color: p.keyText)),
            ),
            _keyCap(
              id: 'space',
              flex: 45,
              child: Icon(Icons.space_bar_rounded, size: 16, color: p.hintText),
            ),
            _keyCap(
              id: 'enter',
              flex: 25,
              baseBg: p.accent,
              child: Icon(Icons.keyboard_return_rounded, size: 16, color: p.accentText),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildT9Grid(ThemePalette p) {
    Widget t9Key(String d, String letters) {
      return _keyCap(
        id: 't9_$d',
        flex: 24,
        height: 36,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(d, style: TextStyle(fontSize: 8.5, color: p.hintText, height: 1.0)),
            Text(
              letters,
              style: TextStyle(
                fontSize: 12 * fontScale,
                fontWeight: FontWeight.w600,
                color: p.keyText,
                height: 1.05,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _keyCap(id: 's1', flex: 14, height: 36, baseBg: p.functionKeyBg, child: Text('，', style: TextStyle(color: p.keyText, fontSize: 13))),
            t9Key('1', '分词'),
            t9Key('2', 'ABC'),
            t9Key('3', 'DEF'),
            _keyCap(id: 't9_bs', flex: 14, height: 36, baseBg: p.functionKeyBg, child: Icon(Icons.backspace_outlined, size: 15, color: p.keyText)),
          ],
        ),
        Row(
          children: [
            _keyCap(id: 's2', flex: 14, height: 36, baseBg: p.functionKeyBg, child: Text('。', style: TextStyle(color: p.keyText, fontSize: 13))),
            t9Key('4', 'GHI'),
            t9Key('5', 'JKL'),
            t9Key('6', 'MNO'),
            _keyCap(id: 't9_re', flex: 14, height: 36, baseBg: p.functionKeyBg, child: Text('重输', style: TextStyle(color: p.keyText, fontSize: 10))),
          ],
        ),
        Row(
          children: [
            _keyCap(id: 's3', flex: 14, height: 36, baseBg: p.functionKeyBg, child: Text('？', style: TextStyle(color: p.keyText, fontSize: 13))),
            t9Key('7', 'PQRS'),
            t9Key('8', 'TUV'),
            t9Key('9', 'WXYZ'),
            _keyCap(id: 't9_ent', flex: 14, height: 36, baseBg: p.accent, child: Icon(Icons.keyboard_return_rounded, size: 16, color: p.accentText)),
          ],
        ),
        Row(
          children: [
            _keyCap(id: 't9_sym', flex: 18, height: 32, baseBg: p.functionKeyBg, child: Text('符', style: TextStyle(color: p.keyText, fontSize: 12))),
            _keyCap(id: 't9_123', flex: 18, height: 32, baseBg: p.functionKeyBg, child: Text('123', style: TextStyle(color: p.keyText, fontSize: 11))),
            _keyCap(id: 't9_sp', flex: 46, height: 32, child: Icon(Icons.space_bar_rounded, size: 16, color: p.hintText)),
            _keyCap(id: 't9_en', flex: 18, height: 32, baseBg: p.functionKeyBg, child: Text('中/英', style: TextStyle(color: p.keyText, fontSize: 11))),
          ],
        ),
      ],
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
      dense: true,
      title: Text(label),
      subtitle: Text(hex),
      trailing: Container(
        width: 28,
        height: 28,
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
