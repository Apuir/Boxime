import 'package:flutter/material.dart';

import '../../ffi/boxime_ffi.dart';
import '../../models/layout.dart';
import '../../models/settings.dart';
import '../../settings/settings_store.dart';

class AppearanceSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;
  final BoximeBridge bridge;

  const AppearanceSettingsPage({
    super.key,
    required this.store,
    required this.bridge,
  });

  @override
  Widget build(BuildContext context) {
    final platformDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final s = store.settings;
        final isDark = s.resolveDark(platformDark);
        final previewPalette = bridge.palette(s.themeStyle, isDark);
        return Scaffold(
          appBar: AppBar(title: const Text('外观与主题')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _PalettePreviewCard(palette: previewPalette, style: s.themeStyle, dark: isDark),
              const SizedBox(height: 16),
              _SectionTitle('键盘主题风格'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final (style, title, subtitle) in const [
                      (ThemeStyle.craft, '纸箱质感', '暖色微圆角键帽与轻浮阴影，默认商业质感'),
                      (ThemeStyle.classicCrisp, '经典利落', '高对比方正键帽，极简无阴影'),
                      (ThemeStyle.dynamic, '动态取色', '跟随主题强调色自动生成高对比色阶'),
                    ])
                      ListTile(
                        title: Text(title),
                        subtitle: Text(subtitle),
                        trailing: Icon(
                          s.themeStyle == style
                              ? Icons.radio_button_checked_rounded
                              : Icons.radio_button_off_rounded,
                          color: s.themeStyle == style
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        onTap: () => store.update((cur) => cur.copyWith(themeStyle: style)),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('深浅色模式'),
              Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (final (mode, desc) in const [
                      (BoximeThemeMode.system, '自动跟随系统深色/浅色切换'),
                      (BoximeThemeMode.light, '始终使用浅色键盘与设置界面'),
                      (BoximeThemeMode.dark, '始终使用深色键盘与设置界面'),
                    ])
                      ListTile(
                        title: Text(mode.label),
                        subtitle: Text(desc),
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
            ],
          ),
        );
      },
    );
  }
}

class _PalettePreviewCard extends StatelessWidget {
  final ThemePalette palette;
  final ThemeStyle style;
  final bool dark;

  const _PalettePreviewCard({
    required this.palette,
    required this.style,
    required this.dark,
  });

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final styleLabel = switch (style) {
      ThemeStyle.craft => '纸箱质感',
      ThemeStyle.classicCrisp => '经典利落',
      ThemeStyle.dynamic => '动态取色',
    };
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
                '$styleLabel · ${dark ? "深色" : "浅色"}',
                style: TextStyle(color: p.keyText, fontWeight: FontWeight.w700, fontSize: 13),
              ),
              const Spacer(),
              Text('实时生效', style: TextStyle(color: p.accent, fontSize: 12, fontWeight: FontWeight.w600)),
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
                    child: Text('空格', style: TextStyle(color: p.hintText, fontSize: 13)),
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
