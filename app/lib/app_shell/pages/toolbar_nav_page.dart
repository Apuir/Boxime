import 'package:flutter/material.dart';

import '../../models/settings.dart';
import '../../settings/settings_store.dart';

class ToolbarNavSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;

  const ToolbarNavSettingsPage({super.key, required this.store});

  static const _toolPool = <BoximeToolId>[
    BoximeToolId.layoutSwitch,
    BoximeToolId.clipboard,
    BoximeToolId.phrases,
    BoximeToolId.textEdit,
    BoximeToolId.resize,
    BoximeToolId.floating,
    BoximeToolId.oneHanded,
    BoximeToolId.symbol,
    BoximeToolId.number,
    BoximeToolId.theme,
    BoximeToolId.voice,
    BoximeToolId.handwriting,
    BoximeToolId.settings,
  ];

  static IconData _toolIcon(BoximeToolId tool) => switch (tool) {
        BoximeToolId.layoutSwitch => Icons.keyboard_outlined,
        BoximeToolId.clipboard => Icons.content_paste_rounded,
        BoximeToolId.phrases => Icons.bolt_rounded,
        BoximeToolId.textEdit => Icons.text_fields_rounded,
        BoximeToolId.resize => Icons.aspect_ratio_rounded,
        BoximeToolId.floating => Icons.picture_in_picture_alt_rounded,
        BoximeToolId.oneHanded => Icons.align_horizontal_right_rounded,
        BoximeToolId.symbol => Icons.emoji_symbols_rounded,
        BoximeToolId.number => Icons.pin_outlined,
        BoximeToolId.theme => Icons.palette_outlined,
        BoximeToolId.voice => Icons.mic_none_rounded,
        BoximeToolId.handwriting => Icons.draw_outlined,
        BoximeToolId.settings => Icons.tune_rounded,
        BoximeToolId.dismiss => Icons.keyboard_hide_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final s = store.settings;
        final nav = s.navBar;
        final toolbar = s.toolbar;
        final pinned = toolbar.pinnedTools;
        final available = [
          for (final t in _toolPool)
            if (!pinned.contains(t)) t,
        ];

        void updateNav(NavBarSettings Function(NavBarSettings) fn) {
          store.update((cur) => cur.copyWith(navBar: fn(cur.navBar)));
        }

        void updatePinned(List<BoximeToolId> next) {
          store.update((cur) => cur.copyWith(toolbar: cur.toolbar.copyWith(pinnedTools: next)));
        }

        return Scaffold(
          appBar: AppBar(title: const Text('工具栏与底部快捷栏')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _SectionTitle('底部全面屏快捷栏（中间空白支持左右滑行光标）'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      title: const Text('启用全面屏底部快捷栏'),
                      subtitle: const Text('停靠键盘下方区域放置左右快捷按钮与光标滑动区'),
                      value: nav.enabled,
                      onChanged: (v) => updateNav((c) => c.copyWith(enabled: v)),
                    ),
                    if (nav.enabled) ...[
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.west_rounded),
                        title: const Text('左侧快捷按钮'),
                        subtitle: const Text('默认切换手机上的系统输入法'),
                        trailing: DropdownButton<NavBarAction>(
                          key: const Key('nav_left_action_dropdown'),
                          value: nav.leftAction,
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final action in NavBarAction.values)
                              DropdownMenuItem(value: action, child: Text(action.label)),
                          ],
                          onChanged: (v) {
                            if (v != null) updateNav((c) => c.copyWith(leftAction: v));
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.east_rounded),
                        title: const Text('右侧快捷按钮'),
                        subtitle: const Text('默认一键打开剪贴板'),
                        trailing: DropdownButton<NavBarAction>(
                          key: const Key('nav_right_action_dropdown'),
                          value: nav.rightAction,
                          underline: const SizedBox.shrink(),
                          items: [
                            for (final action in NavBarAction.values)
                              DropdownMenuItem(value: action, child: Text(action.label)),
                          ],
                          onChanged: (v) {
                            if (v != null) updateNav((c) => c.copyWith(rightAction: v));
                          },
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                        child: Column(
                          children: [
                            _NavSlider(
                              '快捷栏高度（0 = 自动）',
                              nav.heightDp == 0 ? '自动' : '${nav.heightDp.round()} dp',
                              nav.heightDp,
                              0,
                              96,
                              (v) => updateNav((c) => c.copyWith(heightDp: v)),
                            ),
                            _NavSlider(
                              '最低高度兜底',
                              '${nav.minHeightDp.round()} dp',
                              nav.minHeightDp,
                              0,
                              96,
                              (v) => updateNav((c) => c.copyWith(minHeightDp: v)),
                            ),
                            _NavSlider(
                              '图标底部留白',
                              '${nav.bottomGapDp.round()} dp',
                              nav.bottomGapDp,
                              0,
                              48,
                              (v) => updateNav((c) => c.copyWith(bottomGapDp: v)),
                            ),
                            _NavSlider(
                              '两侧按钮内缩边距（左右同步）',
                              '${nav.sideMarginDp.round()} dp',
                              nav.sideMarginDp,
                              0,
                              96,
                              (v) => updateNav((c) => c.copyWith(sideMarginDp: v)),
                            ),
                            _NavSlider(
                              '快捷栏上下位置偏移',
                              '${nav.bottomOffsetDp.round()} dp',
                              nav.bottomOffsetDp,
                              0,
                              48,
                              (v) => updateNav((c) => c.copyWith(bottomOffsetDp: v)),
                            ),
                          ],
                        ),
                      ),
                    ],
                    Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8, bottom: 4),
                        child: TextButton.icon(
                          onPressed: () => updateNav((_) => const NavBarSettings()),
                          icon: const Icon(Icons.restart_alt_rounded, size: 18),
                          label: const Text('恢复默认底栏'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('顶部空闲工具栏'),
              Card(
                child: SwitchListTile.adaptive(
                  title: const Text('右侧显示「收起键盘」按钮'),
                  value: toolbar.showDismissButton,
                  onChanged: (v) => store.update(
                    (cur) => cur.copyWith(toolbar: cur.toolbar.copyWith(showDismissButton: v)),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _SectionTitle(
                      '已置顶工具（拖动左侧手柄排序 · ${pinned.length}/${ToolbarSettings.maxPinnedCount}）',
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        store.update((cur) => cur.copyWith(toolbar: const ToolbarSettings())),
                    child: const Text('恢复默认'),
                  ),
                ],
              ),
              Card(
                clipBehavior: Clip.antiAlias,
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  itemCount: pinned.length,
                  onReorderItem: (oldIndex, newIndex) {
                    final next = List<BoximeToolId>.from(pinned);
                    final moved = next.removeAt(oldIndex);
                    next.insert(newIndex.clamp(0, next.length), moved);
                    updatePinned(next);
                  },
                  itemBuilder: (_, index) {
                    final tool = pinned[index];
                    return ListTile(
                      key: ValueKey('settings_pinned_${tool.wire}'),
                      leading: ReorderableDragStartListener(
                        index: index,
                        child: const Icon(Icons.drag_handle_rounded),
                      ),
                      title: Row(
                        children: [
                          Icon(_toolIcon(tool), size: 19),
                          const SizedBox(width: 10),
                          Text(tool.label),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (index > 0)
                            IconButton(
                              tooltip: '上移',
                              onPressed: () {
                                final next = List<BoximeToolId>.from(pinned);
                                final moved = next.removeAt(index);
                                next.insert(index - 1, moved);
                                updatePinned(next);
                              },
                              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                            ),
                          IconButton(
                            tooltip: '移除',
                            onPressed: pinned.length <= ToolbarSettings.minPinnedCount
                                ? null
                                : () {
                                    final next = List<BoximeToolId>.from(pinned)..remove(tool);
                                    updatePinned(next);
                                  },
                            icon: const Icon(Icons.remove_circle_outline_rounded, size: 20),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),
              _SectionTitle('点击添加到空闲工具栏'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: available.isEmpty
                      ? const Text('已添加全部可用工具')
                      : Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final tool in available)
                              ActionChip(
                                avatar: Icon(_toolIcon(tool), size: 17),
                                label: Text('+ ${tool.label}'),
                                onPressed: pinned.length >= ToolbarSettings.maxPinnedCount
                                    ? null
                                    : () => updatePinned([...pinned, tool]),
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

class _NavSlider extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  const _NavSlider(this.label, this.valueText, this.value, this.min, this.max, this.onChanged);

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
            const Spacer(),
            Text(valueText, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
          ],
        ),
        Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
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
