import 'package:flutter/material.dart';

import '../../ffi/boxime_ffi.dart';
import '../../models/custom_theme.dart';
import '../../models/layout.dart';
import '../../models/settings.dart';
import '../../settings/settings_store.dart';
import 'theme_editor_page.dart';

class AppearanceSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;
  final BoximeBridge bridge;
  final int dynamicSeedArgb;

  const AppearanceSettingsPage({
    super.key,
    required this.store,
    required this.bridge,
    this.dynamicSeedArgb = dynamicSeed,
  });

  @override
  Widget build(BuildContext context) {
    final platformDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final s = store.settings;
        final isDark = s.resolveDark(platformDark);
        final fb = s.feedback;
        final previewPalette = BuiltinThemePresets.resolve(
          themeId: s.selectedThemeId,
          dark: isDark,
          seedArgb: dynamicSeedArgb,
          customThemes: s.customThemes,
          nativePalette: (st, d, {int seed = dynamicSeed}) => bridge.palette(st, d, seed: seed),
        );

        void openNewTheme() {
          final id = 'custom_${DateTime.now().millisecondsSinceEpoch}';
          final spec = CustomThemeSpec.fromPalette(
            id: id,
            name: '自定义主题 ${s.customThemes.length + 1}',
            palette: previewPalette,
          );
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => ThemeEditorPage(store: store, initial: spec, isNew: true),
            ),
          );
        }

        void selectBuiltin(String id, ThemeStyle style) {
          store.update((cur) => cur.copyWith(themeStyle: style, selectedThemeId: id));
        }

        return Scaffold(
          appBar: AppBar(
            title: const Text('外观与主题'),
            actions: [
              TextButton.icon(
                key: const Key('create_custom_theme_btn'),
                onPressed: openNewTheme,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('新建主题'),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _PalettePreviewCard(
                palette: previewPalette,
                label: BuiltinThemePresets.labelFor(s.selectedThemeId, s.customThemes),
                dark: isDark,
              ),
              const SizedBox(height: 16),
              _SectionTitle('内置主题'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final (id, style, title) in const [
                      (BuiltinThemePresets.dynamicId, ThemeStyle.dynamic, '动态取色'),
                      (BuiltinThemePresets.craftId, ThemeStyle.craft, '纸箱质感'),
                      (BuiltinThemePresets.warmNightId, ThemeStyle.craft, '暖夜纸箱'),
                      (BuiltinThemePresets.classicId, ThemeStyle.classicCrisp, '经典利落'),
                      (BuiltinThemePresets.amoledId, ThemeStyle.craft, '暗夜黑'),
                      (BuiltinThemePresets.lightId, ThemeStyle.craft, '素白'),
                    ])
                      ListTile(
                        title: Text(title),
                        trailing: Icon(
                          s.selectedThemeId == id
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          color: s.selectedThemeId == id
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        onTap: () => selectBuiltin(id, style),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(child: _SectionTitle('自定义主题 (${s.customThemes.length})')),
                  TextButton.icon(
                    onPressed: openNewTheme,
                    icon: const Icon(Icons.add_rounded, size: 17),
                    label: const Text('新建'),
                  ),
                ],
              ),
              if (s.customThemes.isEmpty)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.palette_outlined),
                    title: const Text('新建自定义主题'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: openNewTheme,
                  ),
                )
              else
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      for (final custom in s.customThemes)
                        ListTile(
                          leading: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: Color(custom.keyboardBg),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Color(custom.accent), width: 2),
                            ),
                          ),
                          title: Text(custom.name),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (s.selectedThemeId == custom.id)
                                Icon(Icons.check_circle_rounded, color: Theme.of(context).colorScheme.primary, size: 20),
                              IconButton(
                                tooltip: '编辑',
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => ThemeEditorPage(
                                      store: store,
                                      initial: custom,
                                      isNew: false,
                                    ),
                                  ),
                                ),
                                icon: const Icon(Icons.edit_outlined, size: 19),
                              ),
                              IconButton(
                                tooltip: '复制',
                                onPressed: () {
                                  final copy = custom.copyWith(
                                    id: 'custom_${DateTime.now().millisecondsSinceEpoch}',
                                    name: '${custom.name} 副本',
                                  );
                                  store.update((cur) => cur.copyWith(customThemes: [...cur.customThemes, copy]));
                                },
                                icon: const Icon(Icons.copy_rounded, size: 18),
                              ),
                              IconButton(
                                tooltip: '删除',
                                onPressed: () {
                                  store.update((cur) {
                                    final next = cur.customThemes.where((t) => t.id != custom.id).toList();
                                    return cur.copyWith(
                                      customThemes: next,
                                      selectedThemeId: cur.selectedThemeId == custom.id
                                          ? BuiltinThemePresets.craftId
                                          : cur.selectedThemeId,
                                    );
                                  });
                                },
                                icon: const Icon(Icons.delete_outline_rounded, size: 19),
                              ),
                            ],
                          ),
                          onTap: () => store.update((cur) => cur.copyWith(selectedThemeId: custom.id)),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 16),
              _SectionTitle('深浅色'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final mode in BoximeThemeMode.values)
                      ListTile(
                        title: Text(mode.label),
                        trailing: Icon(
                          s.darkMode == mode
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          color: s.darkMode == mode
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        onTap: () => store.update((cur) => cur.copyWith(darkMode: mode)),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('键帽描边与间距'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Column(
                    children: [
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('绘制键帽边框描边'),
                        value: fb.keyBorderStroke,
                        onChanged: (v) => store.update(
                          (cur) => cur.copyWith(feedback: cur.feedback.copyWith(keyBorderStroke: v)),
                        ),
                      ),
                      Row(
                        children: [
                          const Text('水平键距'),
                          const Spacer(),
                          Text('${fb.keyGapHorizontalDp.toStringAsFixed(1)} dp'),
                        ],
                      ),
                      Slider(
                        value: fb.keyGapHorizontalDp,
                        min: 0,
                        max: 8,
                        onChanged: (v) => store.update(
                          (cur) => cur.copyWith(feedback: cur.feedback.copyWith(keyGapHorizontalDp: v)),
                        ),
                      ),
                      Row(
                        children: [
                          const Text('垂直键距'),
                          const Spacer(),
                          Text('${fb.keyGapVerticalDp.toStringAsFixed(1)} dp'),
                        ],
                      ),
                      Slider(
                        value: fb.keyGapVerticalDp,
                        min: 0,
                        max: 8,
                        onChanged: (v) => store.update(
                          (cur) => cur.copyWith(feedback: cur.feedback.copyWith(keyGapVerticalDp: v)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PalettePreviewCard extends StatelessWidget {
  final ThemePalette palette;
  final String label;
  final bool dark;

  const _PalettePreviewCard({
    required this.palette,
    required this.label,
    required this.dark,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.keyboardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.keyShadow.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                '$label (${dark ? "深色" : "浅色"})',
                style: TextStyle(color: p.keyText, fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (final ch in const ['Q', 'W', 'E', 'R', 'T', 'Y'])
                Expanded(
                  child: Container(
                    height: 36,
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    decoration: BoxDecoration(
                      color: p.keyBg,
                      borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                      boxShadow: p.elevationDp == 0
                          ? null
                          : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))],
                    ),
                    child: Center(
                      child: Text(ch, style: TextStyle(color: p.keyText, fontWeight: FontWeight.w600)),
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
                  height: 34,
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  decoration: BoxDecoration(
                    color: p.functionKeyBg,
                    borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                  ),
                  child: Center(
                    child: Text('中/英', style: TextStyle(color: p.keyText, fontSize: 13)),
                  ),
                ),
              ),
              Expanded(
                flex: 4,
                child: Container(
                  height: 34,
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  decoration: BoxDecoration(
                    color: p.keyBg,
                    borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                  ),
                  child: Center(
                    child: Icon(Icons.space_bar_rounded, color: p.hintText, size: 18),
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Container(
                  height: 34,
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

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
