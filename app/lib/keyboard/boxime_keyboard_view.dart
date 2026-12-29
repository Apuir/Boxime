import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../models/settings.dart';
import 'bubble_painter.dart';
import 'candidate_bar.dart';
import 'clipboard_panel.dart';
import 'keyboard_controller.dart';
import 'nav_shortcut_bar.dart';
import 'resize_overlay.dart';
import 'text_edit_panel.dart';
import 'tool_drawer.dart';

class BoximeKeyboardView extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  final BorderRadius? cardRadius;

  /// Optional local drag callbacks used by embedded previews/simulators where
  /// the floating card is positioned inside a Flutter Stack rather than a native window.
  final ValueChanged<Offset>? onLocalFloatingDrag;
  final VoidCallback? onLocalFloatingDragEnd;

  static const height = PreeditStrip.height + CandidateBar.height + 4 * 58 + NavShortcutBar.height;
  static const floatingFooterHeight = 32.0;

  const BoximeKeyboardView(
    this.controller, {
    super.key,
    this.showTelemetry = false,
    this.cardRadius,
    this.onLocalFloatingDrag,
    this.onLocalFloatingDragEnd,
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
  bool longPressAlt = false;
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
  static const _backspaceRepeatDelay = Duration(milliseconds: 360);
  static const _backspaceSlowInterval = Duration(milliseconds: 72);
  static const _backspaceFastInterval = Duration(milliseconds: 40);
  static const _spaceScrubActivateDp = 16.0;

  Duration get _longPressDelay => Duration(milliseconds: c.settings.gesture.longPressDelayMs);
  double get _spaceScrubStepDp => c.settings.gesture.cursorStepDp;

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

  void _showTapPreview(_Press press) {
    if (_press.value != press || press.bubbleShown) return;
    final label = c.shift && press.key.visual.type == 'normal' && press.key.label.length == 1
        ? press.key.label.toUpperCase()
        : press.key.label;
    final g = c.bridge.bubble(
      press.bounds,
      press.hostWidth,
      1,
      cornerRadius: p.cornerRadiusDp,
    );
    _bubble.value = BubblePainter(
      g,
      [KeyBubbleItem(label, press.key.action ?? KeyAction.input('clear'))],
      0,
      p,
    );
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
    // Instant keycap magnification preview on single-character 26-key letters when enabled.
    if (c.settings.feedback.showKeyPopup &&
        key.visual.type == 'normal' &&
        key.label.length == 1 &&
        c.kind == KeyboardKind.qwerty) {
      _showTapPreview(press);
    }
    if (c.settings.gesture.allowLongPressBubble) {
      if (choices.isNotEmpty && c.settings.feedback.showKeyPopup) {
        press.longPressTimer = Timer(_longPressDelay, () => _openBubble(press));
      } else if (key.swipeUp != null) {
        press.longPressTimer = Timer(_longPressDelay, () {
          if (_press.value != press || press.swipe) return;
          press.longPressAlt = true;
          c.editor.performHaptic();
        });
      }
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
    final gestureCfg = c.settings.gesture;
    final isSwipe = gestureCfg.allowSwipeUp &&
        press.key.swipeUp != null &&
        c.bridge.isSwipeUp(
          delta.dx,
          -delta.dy,
          press.bounds.height,
          ratio: gestureCfg.swipeUpRatio,
          directionTan: gestureCfg.swipeUpDirectionTan,
        );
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
    } else if ((press.swipe || press.longPressAlt) && press.key.swipeUp != null) {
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
            child: c.overlay == KeyboardOverlay.resizeMode
                ? KeyboardResizeOverlay(
                    controller: c,
                    floatingMode: c.isFloating,
                    preview: _buildKeyboardSurface(
                      context,
                      forceDockedFooter: !c.isFloating,
                      includeBottomLift: false,
                    ),
                  )
                : _buildNormalShell(context),
          ),
        ),
      );

  Widget _buildNormalShell(BuildContext context) {
    if (c.isFloating) {
      return _buildKeyboardSurface(
        context,
        forceDockedFooter: false,
        includeBottomLift: false,
      );
    }
    final g = c.activeGeometry;
    if (g.widthFraction >= 0.995) {
      return _buildKeyboardSurface(
        context,
        forceDockedFooter: true,
        includeBottomLift: true,
      );
    }
    final radius = widget.cardRadius ?? const BorderRadius.vertical(top: Radius.circular(18));
    return LayoutBuilder(
      builder: (_, box) {
        final fullW = box.maxWidth;
        final boardW = (fullW * g.widthFraction)
            .clamp(fullW * OrientationGeometry.minWidthFraction, fullW)
            .toDouble();
        final spareW = math.max(0.0, fullW - boardW);
        final keyboard = SizedBox(
          width: boardW,
          child: _buildKeyboardSurface(
            context,
            forceDockedFooter: true,
            includeBottomLift: true,
          ),
        );
        final Widget content;
        if (g.horizontalAlign == KeyboardHorizontalAlign.center) {
          content = Center(child: keyboard);
        } else {
          final rail = spareW >= 36
              ? SizedBox(
                  width: spareW,
                  child: _OneHandedRail(controller: c),
                )
              : SizedBox(width: spareW);
          content = Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: g.horizontalAlign == KeyboardHorizontalAlign.left
                ? [keyboard, rail]
                : [rail, keyboard],
          );
        }
        // Keep the entire docked band below PreeditStrip opaque so narrowed or
        // one-handed keyboards never leak underlying app pixels on either side.
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: PreeditStrip.height,
              bottom: 0,
              child: DecoratedBox(
                key: const Key('docked_opaque_backdrop'),
                decoration: BoxDecoration(color: p.keyboardBg, borderRadius: radius),
              ),
            ),
            content,
          ],
        );
      },
    );
  }

  Widget _buildKeyboardSurface(
    BuildContext context, {
    required bool forceDockedFooter,
    required bool includeBottomLift,
  }) {
    final floatingCard = c.isFloating && !forceDockedFooter;
    final radius = floatingCard
        ? BorderRadius.circular(18)
        : (widget.cardRadius ?? const BorderRadius.vertical(top: Radius.circular(18)));

    return LayoutBuilder(builder: (_, box) {
      final totalHeight = box.hasBoundedHeight ? box.maxHeight : BoximeKeyboardView.height;
      // Floating cards render edge-to-edge without reserving 28dp empty air above them,
      // maximizing vertical drag travel on short landscape screens.
      final preeditH = floatingCard ? 0.0 : PreeditStrip.height;
      final navCfg = c.settings.navBar;
      final sysBottom = math.max(
        MediaQuery.viewPaddingOf(context).bottom,
        c.hostMetrics.bottomInsetDp,
      );
      final tappableBottom = c.hostMetrics.tappableBottomInsetDp;
      final showNavBar = !floatingCard && navCfg.enabled && tappableBottom <= 0;
      final baseNavH = showNavBar
          ? (navCfg.heightDp > 0
                  ? math.max(navCfg.heightDp, sysBottom)
                  : math.max(navCfg.minHeightDp, sysBottom)) +
              navCfg.bottomOffsetDp
          : math.max(sysBottom, tappableBottom);
      // In docked mode, bottomOffsetDp expands the opaque bottom chin instead of leaving
      // a transparent window gap, preserving exact key row height as the keyboard lifts.
      final liftH = (!floatingCard && includeBottomLift)
          ? c.activeGeometry.bottomOffsetDp
              .clamp(0.0, math.max(0.0, totalHeight - preeditH - CandidateBar.height - baseNavH - 48.0))
              .toDouble()
          : 0.0;
      final footerH = floatingCard ? BoximeKeyboardView.floatingFooterHeight : (baseNavH + liftH);
      final candidateH = floatingCard ? 44.0 : CandidateBar.height;
      final boardTop = preeditH;
      final keysTop = boardTop + candidateH;
      final bodyHeight = totalHeight - footerH - keysTop;
      final rowHeight = bodyHeight / c.spec.rows.length;
      if (rowHeight <= 0) return const SizedBox.shrink();

      final showToolDrawer = c.overlay == KeyboardOverlay.toolDrawer;
      final showToolbarCustomize = c.overlay == KeyboardOverlay.toolbarCustomize;
      final showClipboard = c.overlay == KeyboardOverlay.clipboardPanel;
      final showPhrases = c.overlay == KeyboardOverlay.phrasePanel;
      final showTextEdit = c.overlay == KeyboardOverlay.textEditPanel;
      final showKeyGrid = !c.expanded &&
          !showToolDrawer &&
          !showToolbarCustomize &&
          !showClipboard &&
          !showPhrases &&
          !showTextEdit;

      return SizedBox(
        height: totalHeight,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // Docked preedit strip sits above candidate bar; floating preedit overlays cleanly only while typing.
            if (!floatingCard)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: preeditH,
                child: PreeditStrip(c),
              ),
            // Main keyboard surface (candidate bar + keys + opaque lifted chin + nav bar).
            Positioned(
              left: 0,
              right: 0,
              top: boardTop,
              bottom: 0,
              child: DecoratedBox(
                key: floatingCard ? null : const Key('docked_keyboard_surface'),
                decoration: BoxDecoration(
                  color: p.keyboardBg,
                  borderRadius: radius,
                  border: floatingCard
                      ? Border.all(color: p.keyShadow.withValues(alpha: 0.55), width: 1)
                      : null,
                  boxShadow: floatingCard
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.22),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ]
                      : null,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: boardTop,
              height: c.expanded ? totalHeight - boardTop - footerH : candidateH,
              child: CandidateBar(c, showTelemetry: widget.showTelemetry, barHeight: candidateH),
            ),
            if (floatingCard && c.isComposingLayout && c.snapshot.preedit.isNotEmpty)
              Positioned(
                left: 0,
                right: 0,
                top: -PreeditStrip.height,
                height: PreeditStrip.height,
                child: PreeditStrip(c),
              ),
            if (showToolDrawer)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: ToolDrawerView(c),
              ),
            if (showToolbarCustomize)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: ToolbarCustomizeView(c),
              ),
            if (showClipboard)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: ClipboardPanelView(c),
              ),
            if (showPhrases)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: PhrasePanelView(c),
              ),
            if (showTextEdit)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: TextEditPanelView(c),
              ),
            if (showKeyGrid) ..._rows(box.maxWidth, keysTop, rowHeight),
            if (floatingCard)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: footerH,
                child: _FloatingFooterBar(
                  controller: c,
                  onLocalDrag: widget.onLocalFloatingDrag,
                  onLocalDragEnd: widget.onLocalFloatingDragEnd,
                ),
              )
            else if (showNavBar && baseNavH > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: navCfg.bottomOffsetDp,
                height: math.max(36.0, baseNavH - navCfg.bottomOffsetDp),
                child: NavShortcutBar(
                  palette: p,
                  cursorStepDp: c.settings.gesture.cursorStepDp,
                  sideMarginDp: navCfg.sideMarginDp,
                  bottomGapDp: navCfg.bottomGapDp,
                  onMove: c.moveCursor,
                  left: _buildNavBarButton(navCfg.leftAction, isLeft: true),
                  right: _buildNavBarButton(navCfg.rightAction, isLeft: false),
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
    });
  }

  Widget _buildNavBarButton(NavBarAction action, {required bool isLeft}) {
    if (action == NavBarAction.none) return const SizedBox.shrink();
    final key = Key(isLeft ? 'nav_left_action_btn' : 'nav_right_action_btn');
    final (icon, tooltip, active) = switch (action) {
      NavBarAction.switchIme => (Icons.language_rounded, '切换输入法', false),
      NavBarAction.clipboard => (
          Icons.content_paste_rounded,
          '剪贴板',
          c.overlay == KeyboardOverlay.clipboardPanel,
        ),
      NavBarAction.phrases => (
          Icons.bolt_rounded,
          '常用语',
          c.overlay == KeyboardOverlay.phrasePanel,
        ),
      NavBarAction.textEdit => (
          Icons.text_fields_rounded,
          '文本编辑',
          c.overlay == KeyboardOverlay.textEditPanel,
        ),
      NavBarAction.symbol => (
          c.kind == KeyboardKind.symbol ? Icons.keyboard_outlined : Icons.emoji_symbols_rounded,
          c.kind == KeyboardKind.symbol ? '返回键盘' : '符号面板',
          c.kind == KeyboardKind.symbol,
        ),
      NavBarAction.number => (Icons.pin_outlined, '数字键盘', c.kind == KeyboardKind.number),
      NavBarAction.toolDrawer => (
          Icons.grid_view_rounded,
          '更多工具',
          c.overlay == KeyboardOverlay.toolDrawer,
        ),
      NavBarAction.resize => (Icons.aspect_ratio_rounded, '调整大小', false),
      NavBarAction.dismiss => (Icons.keyboard_hide_outlined, '收起键盘', false),
      NavBarAction.none => (Icons.circle_outlined, '', false),
    };
    return IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: () => c.executeNavBarAction(action),
      icon: Icon(icon, color: active ? p.accent : p.hintText),
    );
  }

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
      '↵' => c.settings.inputBehavior.enterFollowsEditorAction
          ? switch (c.hostMetrics.imeAction) {
              'search' => Icons.search_rounded,
              'send' => Icons.send_rounded,
              'go' => Icons.arrow_forward_rounded,
              'next' => Icons.keyboard_tab_rounded,
              'done' => Icons.check_rounded,
              _ => Icons.keyboard_return_rounded,
            }
          : Icons.keyboard_return_rounded,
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
    final fontScale = c.activeFontScale;
    return Text(
      label,
      style: TextStyle(
        color: isClearIdle ? p.hintText : ink,
        fontSize: (function || label == '空格' ? 15 : 21) * fontScale,
        fontWeight: FontWeight.w500,
        letterSpacing: label.length > 1 ? 0.3 : 0,
      ),
    );
  }

  Widget _key(KeySpec key, Rect rect, double width) {
    final accent = key.visual.type == 'accent' || (key.label == '⇧' && c.shift);
    final function = key.visual.type == 'function';
    final ink = accent ? p.accentText : p.keyText;
    final fb = c.settings.feedback;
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
              margin: EdgeInsets.symmetric(
                horizontal: fb.keyGapHorizontalDp,
                vertical: fb.keyGapVerticalDp,
              ),
              decoration: BoxDecoration(
                color: down
                    ? p.keyPressed
                    : accent
                        ? p.accent
                        : function
                            ? p.functionKeyBg
                            : p.keyBg,
                borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                border: fb.keyBorderStroke
                    ? Border.all(color: p.keyShadow.withValues(alpha: 0.65), width: 0.9)
                    : null,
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

class _OneHandedRail extends StatelessWidget {
  final KeyboardController controller;

  const _OneHandedRail({required this.controller});

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    return Padding(
      padding: const EdgeInsets.only(top: PreeditStrip.height),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: p.keyboardBg.withValues(alpha: 0.92),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _RailButton(
              key: const Key('one_handed_flip_btn'),
              palette: p,
              tooltip: '切换单手方向',
              icon: controller.activeGeometry.horizontalAlign == KeyboardHorizontalAlign.left
                  ? Icons.chevron_right_rounded
                  : Icons.chevron_left_rounded,
              onTap: controller.flipOneHandedSide,
            ),
            const SizedBox(height: 12),
            _RailButton(
              key: const Key('one_handed_expand_btn'),
              palette: p,
              tooltip: '恢复全宽键盘',
              icon: Icons.open_in_full_rounded,
              onTap: controller.restoreFullWidth,
            ),
          ],
        ),
      ),
    );
  }
}

class _RailButton extends StatelessWidget {
  final ThemePalette palette;
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  const _RailButton({
    super.key,
    required this.palette,
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: palette.functionKeyBg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 19, color: palette.keyText),
          ),
        ),
      ),
    );
  }
}

class _FloatingFooterBar extends StatelessWidget {
  final KeyboardController controller;
  final ValueChanged<Offset>? onLocalDrag;
  final VoidCallback? onLocalDragEnd;

  const _FloatingFooterBar({
    required this.controller,
    this.onLocalDrag,
    this.onLocalDragEnd,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final handle = Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.open_with_rounded, size: 15, color: p.hintText.withValues(alpha: 0.78)),
          const SizedBox(width: 4),
          Text(
            '按住拖动',
            style: TextStyle(fontSize: 11.5, color: p.hintText.withValues(alpha: 0.78)),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        children: [
          Tooltip(
            message: '一键恢复停靠',
            child: IconButton(
              key: const Key('floating_redock_btn'),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 34, height: 30),
              onPressed: controller.redockFloating,
              icon: Icon(Icons.dock_rounded, size: 18, color: p.hintText),
            ),
          ),
          Expanded(
            child: Tooltip(
              message: '按住任意方向拖动悬浮键盘',
              child: onLocalDrag != null
                  ? GestureDetector(
                      key: const Key('floating_drag_handle'),
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: (details) => onLocalDrag!(details.delta),
                      onPanEnd: (_) => onLocalDragEnd?.call(),
                      child: SizedBox.expand(child: handle),
                    )
                  : Listener(
                      key: const Key('floating_drag_handle'),
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (_) => controller.editor.beginFloatingDrag(),
                      onPointerUp: (_) => controller.editor.endFloatingDrag(commit: true),
                      onPointerCancel: (_) => controller.editor.endFloatingDrag(commit: false),
                      child: SizedBox.expand(child: handle),
                    ),
            ),
          ),
          Tooltip(
            message: '调整悬浮键盘大小',
            child: IconButton(
              key: const Key('floating_resize_btn'),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 34, height: 30),
              onPressed: controller.enterResizeMode,
              icon: Icon(Icons.aspect_ratio_rounded, size: 17, color: p.hintText),
            ),
          ),
        ],
      ),
    );
  }
}
