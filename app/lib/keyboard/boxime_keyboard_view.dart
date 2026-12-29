import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/layout.dart';
import 'bubble_painter.dart';
import 'candidate_bar.dart';
import 'keyboard_controller.dart';
import 'nav_shortcut_bar.dart';

class BoximeKeyboardView extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  final BorderRadius? cardRadius;

  static const height = PreeditStrip.height + CandidateBar.height + 4 * 58 + NavShortcutBar.height;

  const BoximeKeyboardView(
    this.controller, {
    super.key,
    this.showTelemetry = false,
    this.cardRadius,
  });

  @override
  State<BoximeKeyboardView> createState() => _KeyboardState();
}

class _Press {
  final KeySpec key;
  final int pointer;
  final Offset start;
  final Rect bounds;
  final double hostWidth;
  final List<KeyBubbleItem> choices;
  List<KeyBubbleItem> visualChoices = const [];
  KeyBubbleGeometry? geometry;
  Timer? longPressTimer;
  Timer? repeatTimer;
  int repeatTicks = 0;
  double lastX;
  double dragOriginX = 0;
  int selected = 0;
  int spaceSteps = 0;
  bool bubbleShown = false;
  bool swipe = false;
  bool handledOnDown = false;
  bool handledOnLongPress = false;
  bool spaceScrubbing = false;

  _Press(this.key, this.pointer, this.start, this.bounds, this.hostWidth, this.choices)
      : lastX = start.dx;

  void cancelTimers() {
    longPressTimer?.cancel();
    longPressTimer = null;
    repeatTimer?.cancel();
    repeatTimer = null;
  }
}

class _KeyboardState extends State<BoximeKeyboardView> {
  static const _longPressDelay = Duration(milliseconds: 220);
  static const _backspaceRepeatDelay = Duration(milliseconds: 360);
  static const _backspaceSlowInterval = Duration(milliseconds: 72);
  static const _backspaceFastInterval = Duration(milliseconds: 40);
  static const _spaceScrubActivateDp = 16.0;
  static const _spaceScrubStepDp = 14.0;

  KeyboardController get c => widget.controller;
  ThemePalette get p => c.palette;
  final _press = ValueNotifier<_Press?>(null);
  final _bubble = ValueNotifier<BubblePainter?>(null);

  @override
  void dispose() {
    _press.value?.cancelTimers();
    _press.dispose();
    _bubble.dispose();
    super.dispose();
  }

  void _openBubble(_Press press) {
    if (_press.value != press || press.bubbleShown || press.choices.isEmpty) return;
    final g = c.bridge.bubble(
      press.bounds,
      press.hostWidth,
      press.choices.length,
      cornerRadius: p.cornerRadiusDp,
    );
    press.geometry = g;
    press.visualChoices = g.reversed ? press.choices.reversed.toList() : press.choices;
    press.selected = g.defaultIndex;
    press.dragOriginX = press.lastX;
    press.bubbleShown = true;
    press.swipe = false;
    c.editor.performHaptic();
    _bubble.value = BubblePainter(g, press.visualChoices, press.selected, p);
  }

  void _startBackspaceRepeat(_Press press) {
    if (press.key.action == null) return;
    press.handledOnDown = true;
    c.dispatch(press.key.action!);
    press.longPressTimer = Timer(_backspaceRepeatDelay, () {
      if (_press.value != press) return;
      void tick(Timer t) {
        if (_press.value != press) {
          t.cancel();
          return;
        }
        press.repeatTicks += 1;
        c.dispatch(press.key.action!);
        if (press.repeatTicks == 8) {
          t.cancel();
          press.repeatTimer = Timer.periodic(_backspaceFastInterval, tick);
        }
      }

      press.repeatTimer = Timer.periodic(_backspaceSlowInterval, tick);
    });
  }

  void _down(KeySpec key, Rect bounds, double width, PointerDownEvent event) {
    if (_press.value != null) return;
    final choices = key.bubble.isNotEmpty
        ? key.bubble
        : [
            if (key.alt != null && key.swipeUp != null) KeyBubbleItem(key.alt!, key.swipeUp!),
          ];
    final press = _Press(key, event.pointer, event.position, bounds, width, choices);
    _press.value = press;

    if (key.label == '⌫' && key.action != null) {
      _startBackspaceRepeat(press);
      return;
    }
    if (key.label == '⇧') {
      press.longPressTimer = Timer(_longPressDelay, () {
        if (_press.value != press) return;
        press.handledOnLongPress = true;
        c.lockCaps();
      });
      return;
    }
    if (choices.isNotEmpty) {
      press.longPressTimer = Timer(_longPressDelay, () => _openBubble(press));
    }
  }

  void _move(PointerEvent e) {
    final press = _press.value;
    if (press == null || press.pointer != e.pointer) return;
    press.lastX = e.position.dx;
    final delta = e.position - press.start;

    // Spacebar horizontal cursor scrubbing (Gboard / WeChat pattern) when idle.
    if (press.key.label == '空格' && c.snapshot.rawInput.isEmpty) {
      if (!press.spaceScrubbing &&
          delta.dx.abs() >= _spaceScrubActivateDp &&
          delta.dx.abs() > delta.dy.abs() * 1.2) {
        press.spaceScrubbing = true;
        press.dragOriginX = press.start.dx + delta.dx.sign * _spaceScrubActivateDp;
        press.spaceSteps = 0;
        press.cancelTimers();
      }
      if (press.spaceScrubbing) {
        final next = ((e.position.dx - press.dragOriginX) / _spaceScrubStepDp).truncate();
        if (next != press.spaceSteps) {
          c.moveCursor(next - press.spaceSteps);
          c.editor.performHaptic();
          press.spaceSteps = next;
        }
        return;
      }
    }

    if (press.bubbleShown) {
      final g = press.geometry!;
      final count = press.visualChoices.length;
      final dx = e.position.dx - press.dragOriginX;
      int idx;
      if (dx.abs() < 10.0 || count <= 1) {
        idx = g.defaultIndex.clamp(0, count - 1);
      } else {
        final cellW = ((g.body.width - g.padding * 2) / count).clamp(26.0, 36.0);
        idx = (g.defaultIndex + (dx / cellW).round()).clamp(0, count - 1);
      }
      if (idx != press.selected) {
        press.selected = idx;
        _bubble.value = BubblePainter(g, press.visualChoices, idx, p);
      }
      return;
    }
    final isSwipe = press.key.swipeUp != null &&
        c.bridge.isSwipeUp(delta.dx, -delta.dy, press.bounds.height);
    if (isSwipe) {
      press.swipe = true;
      press.longPressTimer?.cancel();
    }
  }

  void _end(PointerEvent e, {bool cancel = false}) {
    final press = _press.value;
    if (press == null || press.pointer != e.pointer) return;
    press.cancelTimers();
    if (!cancel) _move(e);
    _press.value = null;
    _bubble.value = null;
    if (cancel || press.handledOnDown || press.handledOnLongPress || press.spaceScrubbing) {
      return;
    }
    if (press.bubbleShown) {
      c.dispatch(press.visualChoices[press.selected].action);
    } else if (press.swipe && press.key.swipeUp != null) {
      c.dispatch(press.key.swipeUp!);
    } else if (press.key.action != null) {
      c.dispatch(press.key.action!);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (_, _) => Material(
          color: Colors.transparent,
          child: DefaultTextStyle(
            style: TextStyle(color: p.keyText, fontSize: 17),
            child: LayoutBuilder(builder: (_, box) {
              final totalHeight = box.hasBoundedHeight ? box.maxHeight : BoximeKeyboardView.height;
              const preeditH = PreeditStrip.height;
              final nav = math.max(NavShortcutBar.height, MediaQuery.viewPaddingOf(context).bottom);
              final boardTop = preeditH;
              final keysTop = boardTop + CandidateBar.height;
              final rowHeight = (totalHeight - nav - keysTop) / c.spec.rows.length;
              if (rowHeight <= 0) return const SizedBox.shrink();
              return SizedBox(
                height: totalHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Floating left-aligned pinyin preedit sits directly ABOVE the candidate bar.
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: preeditH,
                      child: PreeditStrip(c),
                    ),
                    // Main keyboard surface (candidate bar + keys + nav bar).
                    Positioned(
                      left: 0,
                      right: 0,
                      top: boardTop,
                      bottom: 0,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: p.keyboardBg,
                          borderRadius: widget.cardRadius ??
                              const BorderRadius.vertical(top: Radius.circular(18)),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: boardTop,
                      height: c.expanded ? totalHeight - boardTop - nav : CandidateBar.height,
                      child: CandidateBar(c, showTelemetry: widget.showTelemetry),
                    ),
                    if (!c.expanded) ..._rows(box.maxWidth, keysTop, rowHeight),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: nav,
                      child: NavShortcutBar(
                        palette: p,
                        onMove: c.moveCursor,
                        left: IconButton(
                          tooltip: '切换输入法',
                          onPressed: c.editor.requestSwitchIme,
                          icon: const Icon(Icons.language_rounded),
                        ),
                        right: IconButton(
                          tooltip: c.kind == KeyboardKind.symbol ? '返回键盘' : '符号面板',
                          onPressed: () => c.kind == KeyboardKind.symbol
                              ? c.resumeToBase()
                              : c.switchLayout(KeyboardKind.symbol),
                          icon: Icon(
                            c.kind == KeyboardKind.symbol
                                ? Icons.keyboard_outlined
                                : Icons.emoji_symbols_rounded,
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: IgnorePointer(
                        child: ValueListenableBuilder(
                          valueListenable: _bubble,
                          builder: (_, painter, _) => CustomPaint(painter: painter),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          ),
        ),
      );

  Iterable<Widget> _rows(double width, double keysTop, double height) sync* {
    for (final (i, row) in c.spec.rows.indexed) {
      var x = row.leftInset * width;
      for (final key in row.keys) {
        final rect = Rect.fromLTWH(x, keysTop + i * height, key.width * width, key.rowSpan * height);
        x += rect.width;
        yield Positioned.fromRect(
          rect: rect,
          child: switch (key.visual.type) {
            'side_panel' => _side(key.visual),
            'symbol_grid' => _grid(key.visual),
            _ => _key(key, rect, width),
          },
        );
      }
    }
  }

  Widget _side(KeyVisual v) {
    final syllables = c.snapshot.possibleSyllables;
    final items = c.kind == KeyboardKind.t9 && syllables.isNotEmpty
        ? [
            for (final (i, s) in syllables.indexed)
              KeyBubbleItem(s.syllable, KeyAction.input('select_possible_syllable', {'index': i})),
          ]
        : v.items;
    return Container(
      margin: const EdgeInsets.all(3),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: p.functionKeyBg,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
      ),
      child: LayoutBuilder(
        builder: (_, box) => ListView.builder(
          key: ValueKey((c.kind, syllables.isNotEmpty)),
          padding: EdgeInsets.zero,
          itemExtent: box.maxHeight / v.visibleRows,
          itemCount: items.length,
          itemBuilder: (_, i) {
            final selected = items[i].action.type == 'select_category' && i == c.category;
            return InkWell(
              onTap: () => c.dispatch(items[i].action),
              child: ColoredBox(
                color: selected ? p.keyPressed : Colors.transparent,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      items[i].label,
                      style: TextStyle(
                        color: p.keyText,
                        fontSize: c.kind == KeyboardKind.symbol ? 14 : 19,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _grid(KeyVisual v) {
    final symbols = c.category == 0 ? c.recent : v.categories[c.category].symbols;
    if (symbols.isEmpty) {
      return Center(
        child: Text(
          '暂无最近使用的符号',
          style: TextStyle(color: p.hintText, fontSize: 14),
        ),
      );
    }
    return LayoutBuilder(
      builder: (_, box) => GridView.builder(
        key: ValueKey(c.category),
        padding: EdgeInsets.zero,
        physics: v.scrollable ? null : const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: v.columns,
          mainAxisExtent: box.maxHeight / v.visibleRows,
        ),
        itemCount: symbols.length,
        itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.all(2),
          child: Material(
            borderRadius: BorderRadius.circular(p.cornerRadiusDp),
            color: p.keyBg,
            child: InkWell(
              onTap: () => c.selectSymbol(symbols[i]),
              borderRadius: BorderRadius.circular(p.cornerRadiusDp),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(symbols[i], style: TextStyle(fontSize: 19, color: p.keyText)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _keyContent(KeySpec key, Color ink) {
    if (key.label == '⇧') {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.arrow_upward_rounded, color: ink, size: 22),
          if (c.isCapsLock)
            Container(
              width: 14,
              height: 2.5,
              margin: const EdgeInsets.only(top: 1),
              decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(2)),
            ),
        ],
      );
    }
    if (key.label == '中/英') {
      return Text.rich(
        TextSpan(children: [
          TextSpan(
            text: '中',
            style: TextStyle(
              color: c.english ? p.hintText : p.keyText,
              fontSize: c.english ? 13 : 16,
              fontWeight: c.english ? FontWeight.w400 : FontWeight.w700,
            ),
          ),
          TextSpan(
            text: '/',
            style: TextStyle(color: p.hintText, fontSize: 13),
          ),
          TextSpan(
            text: '英',
            style: TextStyle(
              color: c.english ? p.accent : p.hintText,
              fontSize: c.english ? 16 : 13,
              fontWeight: c.english ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
        ]),
      );
    }
    final icon = switch (key.label) {
      '⌫' => Icons.backspace_outlined,
      '↵' => Icons.keyboard_return_rounded,
      _ => null,
    };
    if (icon != null) {
      return Icon(icon, color: ink, size: 23);
    }
    final function = key.visual.type == 'function';
    final isClearIdle = key.label == '清空' && c.snapshot.rawInput.isEmpty;
    final label = c.shift && key.visual.type == 'normal' && key.label.length == 1
        ? key.label.toUpperCase()
        : key.label;
    return Text(
      label,
      style: TextStyle(
        color: isClearIdle ? p.hintText : ink,
        fontSize: function || label == '空格' ? 15 : 21,
        fontWeight: FontWeight.w500,
        letterSpacing: label.length > 1 ? 0.3 : 0,
      ),
    );
  }

  Widget _key(KeySpec key, Rect rect, double width) {
    final accent = key.visual.type == 'accent' || (key.label == '⇧' && c.shift);
    final function = key.visual.type == 'function';
    final ink = accent ? p.accentText : p.keyText;
    return Semantics(
      button: true,
      label: key.label,
      onTap: key.action == null ? null : () => c.dispatch(key.action!),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => _down(key, rect, width, e),
        onPointerMove: _move,
        onPointerUp: _end,
        onPointerCancel: (e) => _end(e, cancel: true),
        child: ValueListenableBuilder(
          valueListenable: _press,
          builder: (_, pressed, child) {
            final down = pressed?.key == key;
            return Container(
              margin: const EdgeInsets.symmetric(horizontal: 2.5, vertical: 3),
              decoration: BoxDecoration(
                color: down
                    ? p.keyPressed
                    : accent
                        ? p.accent
                        : function
                            ? p.functionKeyBg
                            : p.keyBg,
                borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                boxShadow: down || p.elevationDp == 0
                    ? null
                    : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))],
              ),
              child: child,
            );
          },
          child: ExcludeSemantics(
            child: Stack(alignment: Alignment.center, children: [
              if (key.alt != null)
                Positioned(
                  top: 2,
                  right: 5,
                  child: Text(key.alt!, style: TextStyle(fontSize: 10, color: p.hintText)),
                ),
              Positioned.fill(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(3, key.alt == null ? 0 : 7, 3, 0),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _keyContent(key, ink),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
