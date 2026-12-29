import 'dart:async';

import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';
import 'tool_metadata.dart';

/// Compact left-aligned composing strip floating directly above the candidate bar.
/// Reserves fixed vertical height (transparent when idle or on Symbol/Number
/// panels) so keys never jump vertically on the first keypress.
class PreeditStrip extends StatelessWidget {
  final KeyboardController controller;
  static const height = 28.0;

  const PreeditStrip(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final preedit = controller.isComposingLayout ? controller.snapshot.preedit : '';
    if (preedit.isEmpty) return const SizedBox(height: height);
    final p = controller.palette;
    final parts = preedit.split("'");
    return SizedBox(
      height: height,
      child: Align(
        alignment: Alignment.bottomLeft,
        child: Container(
          margin: const EdgeInsets.only(left: 8, bottom: 3, right: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: p.keyBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.keyShadow.withValues(alpha: 0.45), width: 0.8),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.10),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
          ),
          child: Text.rich(
            TextSpan(
              children: [
                for (var i = 0; i < parts.length; i++) ...[
                  if (i > 0)
                    TextSpan(
                      text: "'",
                      style: TextStyle(color: p.accent, fontWeight: FontWeight.w700),
                    ),
                  TextSpan(
                    text: parts[i],
                    style: TextStyle(color: p.keyText, fontWeight: FontWeight.w600),
                  ),
                ],
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, height: 1.15, letterSpacing: 0.2),
          ),
        ),
      ),
    );
  }
}

class CandidateBar extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  static const height = 52.0;

  const CandidateBar(this.controller, {super.key, this.showTelemetry = false});

  @override
  State<CandidateBar> createState() => _CandidateBarState();
}

class _CandidateBarState extends State<CandidateBar> {
  bool _requested = false;
  KeyboardController get c => widget.controller;

  bool _scroll(ScrollNotification event) {
    if (event is ScrollStartNotification) _requested = false;
    if (event is OverscrollNotification &&
        event.overscroll > 0 &&
        !_requested &&
        c.snapshot.hasMoreSingles) {
      _requested = true;
      c.input({'kind': 'load_more_singles'});
    }
    return false;
  }

  Widget _candidate(int index) {
    final candidate = c.snapshot.candidates[index];
    final p = c.palette;
    return InkWell(
      onTap: () => c.dispatch(KeyAction.input('select_candidate', {'index': index})),
      child: Container(
        alignment: Alignment.center,
        constraints: const BoxConstraints(minWidth: 44),
        padding: EdgeInsets.symmetric(horizontal: c.expanded ? 5 : 10),
        decoration: index == 0
            ? BoxDecoration(
                color: p.keyBg,
                borderRadius: BorderRadius.circular(p.cornerRadiusDp),
              )
            : null,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            candidate.text,
            style: TextStyle(
              fontSize: 19,
              fontWeight: index == 0 ? FontWeight.w600 : FontWeight.w400,
              color: p.keyText,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (c.overlay == KeyboardOverlay.toolDrawer) {
      return _ToolDrawerHeader(c);
    }
    if (c.overlay == KeyboardOverlay.toolbarCustomize) {
      return _ToolbarCustomizeHeader(c);
    }
    if (c.overlay == KeyboardOverlay.clipboardPanel) {
      return _ClipboardHeader(c);
    }
    if (c.kind == KeyboardKind.symbol) {
      return _SymbolToolbar(c, showTelemetry: widget.showTelemetry);
    }
    if (c.kind == KeyboardKind.number) {
      return _NumberToolbar(c, showTelemetry: widget.showTelemetry);
    }
    final s = c.snapshot;
    final p = c.palette;
    final count = s.candidates.length;
    const physics = AlwaysScrollableScrollPhysics(parent: ClampingScrollPhysics());
    return Column(children: [
      SizedBox(
        height: CandidateBar.height,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 7),
          child: count > 0 ? _composingRow(count, physics) : _idleToolbar(p),
        ),
      ),
      if (c.expanded && count > 0)
        Expanded(
          child: LayoutBuilder(
            builder: (_, bounds) => NotificationListener<ScrollNotification>(
              onNotification: _scroll,
              child: GridView.builder(
                physics: physics,
                padding: EdgeInsets.zero,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 5,
                  mainAxisExtent: bounds.maxHeight / 5,
                ),
                itemCount: count,
                itemBuilder: (_, i) => _candidate(i),
              ),
            ),
          ),
        ),
    ]);
  }

  Widget _composingRow(int count, ScrollPhysics physics) {
    final s = c.snapshot;
    final p = c.palette;
    return Row(children: [
      Expanded(
        child: !c.expanded
            ? NotificationListener<ScrollNotification>(
                onNotification: _scroll,
                child: ListView.builder(
                  key: ValueKey(s.rawInput),
                  padding: EdgeInsets.zero,
                  physics: physics,
                  scrollDirection: Axis.horizontal,
                  itemCount: count,
                  itemBuilder: (_, i) => _candidate(i),
                ),
              )
            : Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '  候选词 ($count)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.hintText, fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ),
      ),
      if (widget.showTelemetry)
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Text('F0 ${c.fastUs} µs', style: TextStyle(fontSize: 11, color: p.hintText)),
        ),
      if (widget.showTelemetry && s.stage == 'ai_refined_frame1')
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          margin: const EdgeInsets.only(left: 4),
          decoration: BoxDecoration(
            color: p.accent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            'F1 AI',
            style: TextStyle(color: p.accentText, fontSize: 11, fontWeight: FontWeight.bold),
          ),
        ),
      IconButton(
        tooltip: c.expanded ? '收起候选词' : '展开全部候选词',
        onPressed: () => c.expand(!c.expanded),
        color: p.keyText,
        icon: Icon(c.expanded ? Icons.expand_less : Icons.expand_more),
      ),
    ]);
  }

  Widget _idleToolbar(ThemePalette p) {
    final pinned = c.settings.toolbar.pinnedTools;
    final notice = c.statusNotice;
    return Row(
      children: [
        _ToolIcon(
          key: const Key('toolbar_expand_btn'),
          palette: p,
          icon: Icons.grid_view_rounded,
          tooltip: '展开更多工具',
          active: false,
          onTap: c.toggleToolDrawer,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: notice != null
              ? GestureDetector(
                  onTap: c.clearNotice,
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: p.functionKeyBg,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      notice,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.keyText),
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (_, constraints) {
                    const minSlotWidth = 42.0;
                    final fitsWithoutScroll = pinned.length * minSlotWidth <= constraints.maxWidth;
                    if (fitsWithoutScroll) {
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          for (final tool in pinned) _buildPinnedItem(p, tool),
                        ],
                      );
                    }
                    return ListView.separated(
                      scrollDirection: Axis.horizontal,
                      physics: const ClampingScrollPhysics(),
                      itemCount: pinned.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 4),
                      itemBuilder: (_, i) => _buildPinnedItem(p, pinned[i]),
                    );
                  },
                ),
        ),
        if (widget.showTelemetry)
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 2),
            child: Text('F0 ${c.fastUs} µs', style: TextStyle(fontSize: 11, color: p.hintText)),
          ),
        if (c.settings.toolbar.showDismissButton) ...[
          const SizedBox(width: 2),
          _ToolIcon(
            key: const Key('toolbar_dismiss_btn'),
            palette: p,
            icon: Icons.keyboard_hide_outlined,
            tooltip: '收起键盘',
            onTap: () => c.executeTool(BoximeToolId.dismiss),
          ),
        ],
      ],
    );
  }

  Widget _buildPinnedItem(ThemePalette p, BoximeToolId tool) {
    final spec = describeTool(tool, c);
    return _ToolIcon(
      key: ValueKey('toolbar_item_${tool.wire}'),
      palette: p,
      icon: spec.icon,
      tooltip: spec.tooltip,
      active: spec.active,
      onTap: () => c.executeTool(tool),
    );
  }
}

class _ToolDrawerHeader extends StatelessWidget {
  final KeyboardController controller;

  const _ToolDrawerHeader(this.controller);

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final notice = controller.statusNotice;
    return SizedBox(
      height: CandidateBar.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回键盘',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                notice ?? '更多工具',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: p.keyText,
                  fontSize: notice != null ? 13 : 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            _ToolPill(
              palette: p,
              icon: Icons.edit_outlined,
              label: '自定义',
              tooltip: '自定义工具栏排序',
              onTap: controller.openToolbarCustomize,
            ),
            const SizedBox(width: 6),
            _ToolIcon(
              palette: p,
              icon: Icons.close_rounded,
              tooltip: '关闭工具面板',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolbarCustomizeHeader extends StatelessWidget {
  final KeyboardController controller;

  const _ToolbarCustomizeHeader(this.controller);

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return SizedBox(
      height: CandidateBar.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回工具箱',
              onTap: () => controller.setOverlay(KeyboardOverlay.toolDrawer),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                '自定义工具栏',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            _ToolPill(
              palette: p,
              label: '重置',
              tooltip: '恢复默认工具栏',
              onTap: controller.resetToolbar,
            ),
            const SizedBox(width: 6),
            _ToolPill(
              palette: p,
              label: '完成',
              tooltip: '完成自定义',
              active: true,
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClipboardHeader extends StatelessWidget {
  final KeyboardController controller;

  const _ClipboardHeader(this.controller);

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final items = controller.clipboardItems;
    final hasUnpinned = items.any((e) => !e.pinned);
    return SizedBox(
      height: CandidateBar.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
        child: Row(
          children: [
            _ToolIcon(
              palette: p,
              icon: Icons.arrow_back_rounded,
              tooltip: '返回键盘',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                items.isEmpty ? '剪贴板' : '剪贴板 (${items.length})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            if (hasUnpinned) ...[
              _ToolPill(
                palette: p,
                label: '清空',
                tooltip: '清空未置顶剪贴板记录',
                onTap: () => controller.clearClipboardEntries(includePinned: false),
              ),
              const SizedBox(width: 6),
            ],
            _ToolIcon(
              palette: p,
              icon: Icons.close_rounded,
              tooltip: '关闭剪贴板',
              onTap: () => controller.setOverlay(KeyboardOverlay.none),
            ),
          ],
        ),
      ),
    );
  }
}

class _SymbolToolbar extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;

  const _SymbolToolbar(this.controller, {this.showTelemetry = false});

  @override
  State<_SymbolToolbar> createState() => _SymbolToolbarState();
}

class _SymbolToolbarState extends State<_SymbolToolbar> {
  Timer? _delay;
  Timer? _repeat;

  void _startDelete() {
    widget.controller.dispatch(KeyAction.input('backspace'));
    _delay?.cancel();
    _repeat?.cancel();
    _delay = Timer(const Duration(milliseconds: 360), () {
      _repeat = Timer.periodic(const Duration(milliseconds: 65), (_) {
        widget.controller.dispatch(KeyAction.input('backspace'));
      });
    });
  }

  void _stopDelete() {
    _delay?.cancel();
    _repeat?.cancel();
    _delay = null;
    _repeat = null;
  }

  @override
  void dispose() {
    _stopDelete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final p = c.palette;
    return SizedBox(
      height: CandidateBar.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
        child: Row(children: [
          Text(
            c.currentSymbolCategoryName,
            style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              c.symbolLocked ? '连续输入' : '点击自动返回',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: p.hintText, fontSize: 12),
            ),
          ),
          const Spacer(),
          _ToolPill(
            palette: p,
            icon: c.symbolLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
            label: c.symbolLocked ? '已锁定' : '锁定',
            tooltip: c.symbolLocked ? '取消锁定（单次输入后自动返回）' : '锁定符号面板（连续输入）',
            active: c.symbolLocked,
            onTap: c.toggleSymbolLock,
          ),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: '删除',
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) => _startDelete(),
              onPointerUp: (_) => _stopDelete(),
              onPointerCancel: (_) => _stopDelete(),
              child: Container(
                height: 34,
                width: 38,
                decoration: BoxDecoration(
                  color: p.functionKeyBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.backspace_outlined, size: 18, color: p.keyText),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _ToolIcon(
            palette: p,
            icon: Icons.close_rounded,
            tooltip: '返回上一层键盘',
            onTap: c.popLayout,
          ),
        ]),
      ),
    );
  }
}

class _NumberToolbar extends StatelessWidget {
  final KeyboardController controller;
  final bool showTelemetry;

  const _NumberToolbar(this.controller, {this.showTelemetry = false});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return SizedBox(
      height: CandidateBar.height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 10),
        child: Row(children: [
          Text(
            '数字键盘',
            style: TextStyle(color: p.keyText, fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const Spacer(),
          if (showTelemetry)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                'F0 ${controller.fastUs} µs',
                style: TextStyle(fontSize: 11, color: p.hintText),
              ),
            ),
          _ToolPill(
            palette: p,
            icon: Icons.keyboard_return_rounded,
            label: '返回',
            tooltip: '返回上一层键盘',
            onTap: controller.popLayout,
          ),
        ]),
      ),
    );
  }
}

class _ToolPill extends StatelessWidget {
  final ThemePalette palette;
  final IconData? icon;
  final String label;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  const _ToolPill({
    required this.palette,
    required this.label,
    required this.tooltip,
    required this.onTap,
    this.icon,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = active ? palette.accent : palette.functionKeyBg;
    final fg = active ? palette.accentText : palette.keyText;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: fg),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ToolIcon extends StatelessWidget {
  final ThemePalette palette;
  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  const _ToolIcon({
    super.key,
    required this.palette,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final bg = active ? palette.accent : Colors.transparent;
    final fg = active ? palette.accentText : palette.hintText;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            height: 36,
            width: 36,
            child: Icon(icon, size: 20, color: fg),
          ),
        ),
      ),
    );
  }
}
