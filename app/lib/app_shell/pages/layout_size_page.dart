import 'package:flutter/material.dart';

import '../../models/layout.dart';
import '../../models/settings.dart';
import '../../settings/settings_store.dart';

class LayoutSizeSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;

  const LayoutSizeSettingsPage({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final s = store.settings;
        final portrait = s.geometry.portrait;
        final landscape = s.geometry.landscape;
        final prefs = s.layoutPreferences;

        void updatePortrait(OrientationGeometry Function(OrientationGeometry) fn) {
          store.update(
            (cur) => cur.copyWith(
              geometry: cur.geometry.updateForOrientation(
                isLandscape: false,
                geometry: fn(cur.geometry.portrait),
              ),
            ),
          );
        }

        void updateLandscape(OrientationGeometry Function(OrientationGeometry) fn) {
          store.update(
            (cur) => cur.copyWith(
              geometry: cur.geometry.updateForOrientation(
                isLandscape: true,
                geometry: fn(cur.geometry.landscape),
              ),
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(title: const Text('键盘布局与尺寸')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _SectionTitle('中文默认输入方式'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('中文主输入槽（英文槽固定为 26 键）', style: TextStyle(fontSize: 13)),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<KeyboardKind>(
                          segments: const [
                            ButtonSegment(
                              value: KeyboardKind.t9,
                              icon: Icon(Icons.dialpad_rounded),
                              label: Text('九键拼音'),
                            ),
                            ButtonSegment(
                              value: KeyboardKind.qwerty,
                              icon: Icon(Icons.keyboard_outlined),
                              label: Text('26 键全拼'),
                            ),
                          ],
                          selected: {s.chineseSlot},
                          onSelectionChanged: (v) =>
                              store.update((cur) => cur.copyWith(chineseSlot: v.first)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('竖屏键盘尺寸与单手靠边'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _SliderRow(
                        label: '键盘高度',
                        valueText: '${portrait.heightDp.round()} dp',
                        value: portrait.heightDp.clamp(160.0, 760.0),
                        min: 160,
                        max: 760,
                        onChanged: (v) =>
                            updatePortrait((g) => g.copyWith(heightDp: v, isLandscape: false)),
                      ),
                      _SliderRow(
                        label: '键盘宽度',
                        valueText: '${(portrait.widthFraction * 100).round()}%',
                        value: portrait.widthFraction.clamp(0.45, 1.0),
                        min: 0.45,
                        max: 1.0,
                        onChanged: (v) => updatePortrait((g) => g.copyWith(
                              widthFraction: v,
                              horizontalAlign: v >= 0.99
                                  ? KeyboardHorizontalAlign.center
                                  : g.horizontalAlign,
                              isLandscape: false,
                            )),
                      ),
                      _SliderRow(
                        label: '底部留白偏移',
                        valueText: '${portrait.bottomOffsetDp.round()} dp',
                        value: portrait.bottomOffsetDp.clamp(0.0, 280.0),
                        min: 0,
                        max: 280,
                        onChanged: (v) => updatePortrait(
                          (g) => g.copyWith(bottomOffsetDp: v, isLandscape: false),
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text('水平靠边（单手模式）', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<KeyboardHorizontalAlign>(
                          segments: const [
                            ButtonSegment(value: KeyboardHorizontalAlign.left, label: Text('靠左')),
                            ButtonSegment(value: KeyboardHorizontalAlign.center, label: Text('居中')),
                            ButtonSegment(value: KeyboardHorizontalAlign.right, label: Text('靠右')),
                          ],
                          selected: {portrait.horizontalAlign},
                          onSelectionChanged: (values) {
                            final align = values.first;
                            updatePortrait((g) {
                              final nextW = align == KeyboardHorizontalAlign.center
                                  ? 1.0
                                  : (g.widthFraction > 0.96
                                      ? OrientationGeometry.oneHandedDefaultWidthFraction
                                      : g.widthFraction);
                              return g.copyWith(
                                horizontalAlign: align,
                                widthFraction: nextW,
                                isLandscape: false,
                              );
                            });
                          },
                        ),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () =>
                              updatePortrait((_) => const OrientationGeometry.portraitDefault()),
                          icon: const Icon(Icons.restart_alt_rounded, size: 18),
                          label: const Text('恢复竖屏默认'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('横屏与悬浮键盘'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('横屏自动切换悬浮键盘'),
                        subtitle: const Text('旋转至横屏时自动弹出可自由拖动的悬浮卡片'),
                        value: landscape.floatingAutoLandscape,
                        onChanged: (v) => updateLandscape(
                          (g) => g.copyWith(
                            floatingAutoLandscape: v,
                            floatingEnabled: v,
                            isLandscape: true,
                          ),
                        ),
                      ),
                      _SliderRow(
                        label: '横屏悬浮卡片高度',
                        valueText: '${landscape.floatingHeightDp.round()} dp',
                        value: landscape.floatingHeightDp.clamp(180.0, 420.0),
                        min: 180,
                        max: 420,
                        onChanged: (v) => updateLandscape(
                          (g) => g.copyWith(floatingHeightDp: v, isLandscape: true),
                        ),
                      ),
                      _SliderRow(
                        label: '横屏停靠高度',
                        valueText: '${landscape.heightDp.round()} dp',
                        value: landscape.heightDp.clamp(160.0, 420.0),
                        min: 160,
                        max: 420,
                        onChanged: (v) => updateLandscape(
                          (g) => g.copyWith(heightDp: v, isLandscape: true),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () =>
                              updateLandscape((_) => const OrientationGeometry.landscapeDefault()),
                          icon: const Icon(Icons.restart_alt_rounded, size: 18),
                          label: const Text('恢复横屏默认'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('26 键底行按键'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      title: const Text('互换 中/英 与 123 位置'),
                      subtitle: const Text('九键与 26 键同步生效，数字键盘返回键自动跟随'),
                      value: prefs.schemaSwitchOnRight,
                      onChanged: (v) => store.update(
                        (cur) => cur.copyWith(layoutPreferences: prefs.copyWith(right: v)),
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('空格左侧显示句号键'),
                      value: prefs.showDot,
                      onChanged: (v) => store.update(
                        (cur) => cur.copyWith(layoutPreferences: prefs.copyWith(dot: v)),
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('空格右侧显示逗号键'),
                      value: prefs.showComma,
                      onChanged: (v) => store.update(
                        (cur) => cur.copyWith(layoutPreferences: prefs.copyWith(comma: v)),
                      ),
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

class _SliderRow extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const Spacer(),
            Text(
              valueText,
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        Slider(value: value, min: min, max: max, onChanged: onChanged),
      ],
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
