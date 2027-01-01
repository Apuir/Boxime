import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/engine.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import 'bubble_painter.dart';
import 'candidate_bar.dart';
import 'clipboard_panel.dart';
import 'handwriting_panel.dart';
import 'keyboard_controller.dart';
import 'nav_shortcut_bar.dart';
import 'resize_overlay.dart';
import 'syllable_hint.dart';
import 'text_edit_panel.dart';
import 'tool_drawer.dart';
import 'voice_overlay.dart';

class BoximeKeyboardView extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  final BorderRadius? cardRadius;

  /// Optional local drag callbacks used by embedded previews/simulators where
  /// the floating card is positioned inside a Flutter Stack rather than a native window.
  final ValueChanged<Offset>? onLocalFloatingDrag;
  final VoidCallback? onLocalFloatingDragEnd;

  static const height = PreeditStrip.height + CandidateBar.height + 4 * 58 + NavShortcutBar.height;
  static const floatingFooterHeight = 18.0;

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
  bool backspaceRepeating = false;
  bool backspaceSwipeClear = false;
  bool backspaceInFlight = false;
  bool backspaceExhausted = false;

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
  static const _bubbleSwipeDeadZoneDp = 8.0;
  static const _bubbleSwipeStepDp = 16.0;

  Duration get _longPressDelay => Duration(milliseconds: c.settings.gesture.longPressDelayMs);
  double get _spaceScrubStepDp => c.settings.gesture.cursorStepDp;

  KeyboardController get c => widget.controller;
  ThemePalette get p => c.palette;
  final _press = ValueNotifier<_Press?>(null);
  final _bubble = ValueNotifier<BubblePainter?>(null);

  late int _session;

  @override
  void initState() {
    super.initState();
    _session = c.sessionEpoch;
    c.addListener(_checkSession);
  }

  @override
  void didUpdateWidget(BoximeKeyboardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == c) return;
    oldWidget.controller.removeListener(_checkSession);
    _session = -1;
    _checkSession();
    c.addListener(_checkSession);
  }

  // A finger may still be down while Android replaces the active InputConnection.
  void _checkSession() {
    if (_session == c.sessionEpoch) return;
    _session = c.sessionEpoch;
    _press.value?.cancelTimers();
    _press.value = null;
    _bubble.value = null;
  }

  @override
  void dispose() {
    c.removeListener(_checkSession);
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

  static bool _isSpaceKey(KeySpec key) =>
      key.action?.type == 'input' &&
      key.action?.value is Map &&
      (key.action!.value as Map)['kind'] == 'space';

  Future<void> _performBackspaceTick(_Press press, {required bool first}) async {
    if (press.backspaceInFlight || press.backspaceExhausted) return;
    press.backspaceInFlight = true;
    try {
      final res = await c.backspaceStep(giveHapticOnEmpty: first);
      if (!res.deleted || !res.hasMore) {
        press.backspaceExhausted = true;
        press.repeatTimer?.cancel();
        press.repeatTimer = null;
      }
    } finally {
      press.backspaceInFlight = false;
    }
  }

  void _startBackspaceRepeat(_Press press) {
    if (press.key.action == null) return;
    // Defer single-char deletion until release (or repeat timeout) so swiping up on
    // Backspace can cleanly preview and trigger "清空" without deleting a char first.
    press.longPressTimer = Timer(_backspaceRepeatDelay, () {
      if (_press.value != press || press.backspaceSwipeClear) return;
      press.backspaceRepeating = true;
      press.handledOnLongPress = true;
      unawaited(_performBackspaceTick(press, first: true));
      void tick(Timer t) {
        if (_press.value != press || press.backspaceExhausted) {
          t.cancel();
          return;
        }
        press.repeatTicks += 1;
        unawaited(_performBackspaceTick(press, first: false));
        if (press.repeatTicks == 8 && !press.backspaceExhausted) {
          t.cancel();
          press.repeatTimer = Timer.periodic(_backspaceFastInterval, tick);
        }
      }

      press.repeatTimer = Timer.periodic(_backspaceSlowInterval, tick);
    });
  }

  void _showClearFieldBubble(_Press press) {
    final g = c.bridge.bubble(
      press.bounds,
      press.hostWidth,
      1,
      cornerRadius: p.cornerRadiusDp,
    );
    _bubble.value = BubblePainter(
      g,
      [KeyBubbleItem('清空', KeyAction.input('clear'))],
      0,
      p,
    );
  }

  void _showTapPreview(_Press press) {
    if (_press.value != press || press.bubbleShown) return;
    final label = c.shift && press.key.visual.type == 'normal' && press.key.label.length == 1
        ? press.key.label.toUpperCase()
        : press.key.label;
    // Compute single-key tap magnification locally without FFI JSON round-trip.
    final w = math
        .max(press.bounds.width * 1.18, 44.0)
        .clamp(36.0, math.max(36.0, press.hostWidth - 8.0))
        .toDouble();
    const h = 46.0;
    const gap = 6.0;
    final maxLeft = math.max(4.0, press.hostWidth - 4.0 - w);
    final left = (press.bounds.center.dx - w * 0.5).clamp(4.0, maxLeft).toDouble();
    final g = KeyBubbleGeometry(
      Rect.fromLTWH(left, press.bounds.top - gap - h, w, h),
      4.0,
      press.bounds.center.dx,
      press.bounds.top,
      6.0,
      1,
      0,
      false,
    );
    _bubble.value = BubblePainter(
      g,
      [KeyBubbleItem(label, press.key.action ?? KeyAction.input('clear'))],
      0,
      p,
      highlightSelected: false,
    );
  }

  void _commitPreviousOnRollover(_Press prev) {
    prev.cancelTimers();
    _press.value = null;
    _bubble.value = null;
    if (prev.handledOnDown || prev.handledOnLongPress || prev.spaceScrubbing) return;
    if ((prev.swipe || prev.longPressAlt) && prev.key.swipeUp != null) {
      c.dispatch(prev.key.swipeUp!);
    } else if (prev.key.action != null) {
      c.dispatch(prev.key.action!);
    }
  }

  void _down(KeySpec key, Rect bounds, double width, PointerDownEvent event) {
    final existing = _press.value;
    if (existing != null) {
      if (existing.pointer == event.pointer) return;
      // Ignore second finger only while actively selecting a popup bubble,
      // scrubbing cursor, or holding repeating backspace.
      if (existing.bubbleShown ||
          existing.spaceScrubbing ||
          existing.backspaceRepeating ||
          existing.backspaceSwipeClear) {
        return;
      }
      // Shift-chord: holding Shift with one thumb while tapping a letter with the other.
      if (existing.key.label == '⇧') {
        if (!c.shift) c.toggleShift();
        existing.cancelTimers();
        existing.handledOnDown = true;
        _press.value = null;
        _bubble.value = null;
      } else {
        // Two-thumb fast rollover: commit the first thumb's key immediately
        // instead of dropping the second thumb's press.
        _commitPreviousOnRollover(existing);
      }
    }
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
    if (c.passwordField) return;
    if ((c.kind == KeyboardKind.t9 || c.kind == KeyboardKind.qwerty) && _isSpaceKey(key)) {
      if (!c.settings.gesture.longPressSpaceVoice) return;
      press.longPressTimer = Timer(_longPressDelay, () {
        if (_press.value != press || press.spaceScrubbing || press.swipe) return;
        press.handledOnLongPress = true;
        _bubble.value = null;
        c.editor.performHaptic();
        c.openVoiceOverlay();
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

    // Backspace swipe-up reveals "清空" popup and clears the entire host input field
    // on release (strictly distinct from the separate T9 "清空" key that clears preedit only).
    if (press.key.label == '⌫') {
      if (c.passwordField || press.backspaceRepeating) return;
      final gestureCfg = c.settings.gesture;
      final swipeUp = c.bridge.isSwipeUp(
        delta.dx,
        -delta.dy,
        press.bounds.height,
        ratio: gestureCfg.swipeUpRatio * 0.72,
        directionTan: gestureCfg.swipeUpDirectionTan,
      );
      if (swipeUp && !press.backspaceSwipeClear) {
        press.backspaceSwipeClear = true;
        press.cancelTimers();
        c.editor.performHaptic();
        _showClearFieldBubble(press);
      } else if (!swipeUp && press.backspaceSwipeClear && -delta.dy < press.bounds.height * 0.25) {
        press.backspaceSwipeClear = false;
        _bubble.value = null;
      }
      return;
    }

    // Spacebar horizontal cursor scrubbing (Gboard / WeChat pattern) when idle.
    if (_isSpaceKey(press.key) && c.snapshot.rawInput.isEmpty) {
      if (!press.spaceScrubbing &&
          !press.swipe &&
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
      if (dx.abs() < _bubbleSwipeDeadZoneDp || count <= 1) {
        idx = g.defaultIndex.clamp(0, count - 1);
      } else {
        // Step every 16dp past an 8dp deadzone so even 5-item edge keys reach
        // every choice comfortably without hitting the screen bezel.
        final steps = 1 + ((dx.abs() - _bubbleSwipeDeadZoneDp) / _bubbleSwipeStepDp).floor();
        final delta = dx < 0 ? -steps : steps;
        idx = (g.defaultIndex + delta).clamp(0, count - 1);
      }
      if (idx != press.selected) {
        press.selected = idx;
        c.editor.performHaptic();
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
    if (press.backspaceSwipeClear) {
      c.clearEntireInputField();
      return;
    }
    if (press.key.label == '⌫' && press.key.action != null) {
      unawaited(c.backspaceStep(giveHapticOnEmpty: true));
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
          key: ValueKey((c, c.sessionEpoch)),
          color: Colors.transparent,
          child: DefaultTextStyle.merge(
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
    if (c.handwritingFullScreen) {
      final navCfg = c.settings.navBar;
      final sysBottom = math.max(
        MediaQuery.viewPaddingOf(context).bottom,
        c.hostMetrics.bottomInsetDp,
      );
      final tappableBottom = c.hostMetrics.tappableBottomInsetDp;
      final showNavBar = navCfg.enabled && tappableBottom <= 0;
      final navH = showNavBar
          ? (navCfg.heightDp > 0
              ? math.max(navCfg.heightDp, sysBottom)
              : math.max(navCfg.minHeightDp, sysBottom))
          : math.max(sysBottom, tappableBottom);
      return HandwritingPanelView(
        c,
        fullScreen: true,
        fullScreenCandidateBar: CandidateBar(c, showTelemetry: widget.showTelemetry, barHeight: 50.0),
        fullScreenNavBar: showNavBar && navH > 0
            ? SizedBox(
                height: math.max(36.0, navH),
                child: NavShortcutBar(
                  palette: p,
                  cursorStepDp: c.settings.gesture.cursorStepDp,
                  sideMarginDp: navCfg.sideMarginDp,
                  bottomGapDp: navCfg.bottomGapDp,
                  onMove: c.moveCursor,
                  left: _buildNavBarButton(navCfg.leftAction, isLeft: true),
                  right: _buildNavBarButton(navCfg.rightAction, isLeft: false),
                ),
              )
            : (navH > 0 ? SizedBox(height: navH) : null),
      );
    }
    if (c.isFloating) {
      return _buildKeyboardSurface(
        context,
        forceDockedFooter: false,
        includeBottomLift: false,
      );
    }
    final g = c.activeGeometry;
    Widget wrapDockedGuard(Widget child) {
      // Defensive guard: even during a 1-frame window resize transition leaving
      // full-screen handwriting, never stretch a docked keyboard to full screen.
      return LayoutBuilder(
        builder: (_, box) {
          final expectedH = g.heightDp + g.bottomOffsetDp;
          if (box.hasBoundedHeight && box.maxHeight > expectedH + 120.0) {
            return Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(width: box.maxWidth, height: expectedH, child: child),
            );
          }
          return child;
        },
      );
    }

    if (g.widthFraction >= 0.995) {
      return wrapDockedGuard(
        _buildKeyboardSurface(
          context,
          forceDockedFooter: true,
          includeBottomLift: true,
        ),
      );
    }
    final radius = widget.cardRadius ?? const BorderRadius.vertical(top: Radius.circular(18));
    return wrapDockedGuard(
      LayoutBuilder(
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
      ),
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
      final showThemePicker = c.overlay == KeyboardOverlay.themePicker;
      final showClipboard = c.overlay == KeyboardOverlay.clipboardPanel;
      final showPhrases = c.overlay == KeyboardOverlay.phrasePanel;
      final showTextEdit = c.overlay == KeyboardOverlay.textEditPanel;
      final showVoice = c.overlay == KeyboardOverlay.voiceOverlay;
      final showHandwriting = c.kind == KeyboardKind.handwriting &&
          !showToolDrawer &&
          !showToolbarCustomize &&
          !showThemePicker &&
          !showClipboard &&
          !showPhrases &&
          !showTextEdit &&
          !showVoice;
      final showKeyGrid = !c.expanded &&
          !showToolDrawer &&
          !showToolbarCustomize &&
          !showThemePicker &&
          !showClipboard &&
          !showPhrases &&
          !showTextEdit &&
          !showVoice &&
          !showHandwriting;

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
            if (showThemePicker)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: ThemePickerView(c),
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
            if (showVoice)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: VoiceOverlayView(c),
              ),
            if (showHandwriting)
              Positioned(
                left: 0,
                right: 0,
                top: keysTop,
                height: bodyHeight,
                child: HandwritingPanelView(c, fullScreen: false),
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
                // Ride directly beneath the bottom key row whenever docked lift is active,
                // matching the live resize preview pixel-for-pixel.
                bottom: liftH + navCfg.bottomOffsetDp,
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
    if (action == NavBarAction.none ||
        (c.passwordField && action != NavBarAction.switchIme && action != NavBarAction.dismiss)) {
      return const SizedBox.shrink();
    }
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
    final showSyllables = c.kind == KeyboardKind.t9 && syllables.isNotEmpty;
    final items = showSyllables
        ? [
            for (final (i, s) in syllables.indexed)
              KeyBubbleItem(s.syllable, KeyAction.input('select_possible_syllable', {'index': i})),
          ]
        : v.items;
    final fb = c.settings.feedback;
    return _ScrollableSidebar(
      key: ValueKey((c.kind, showSyllables, showSyllables ? c.snapshot.t9SyllableSlotKey : '')),
      palette: p,
      margin: EdgeInsets.symmetric(
        horizontal: fb.keyGapHorizontalDp,
        vertical: fb.keyGapVerticalDp,
      ),
      visibleRows: v.visibleRows,
      items: items,
      isSymbolCategory: c.kind == KeyboardKind.symbol || c.kind == KeyboardKind.emoji,
      selectedCategory: c.activeCategory,
      syllables: showSyllables ? syllables : const [],
      inferred: showSyllables ? c.snapshot.inferredT9Syllable : null,
      onDispatch: c.dispatch,
    );
  }

  Widget _grid(KeyVisual v) {
    final isEmoji = c.kind == KeyboardKind.emoji;
    final cat = c.activeCategory;
    final symbols = cat == 0 ? c.activeRecents : v.categories[cat].symbols;
    if (symbols.isEmpty) {
      return Center(
        child: Text(
          isEmoji ? '暂无最近使用的表情' : '暂无最近使用的符号',
          style: TextStyle(color: p.hintText, fontSize: 14),
        ),
      );
    }
    final fb = c.settings.feedback;
    return LayoutBuilder(
      builder: (_, box) => GridView.builder(
        key: ValueKey((c.kind, cat)),
        padding: EdgeInsets.zero,
        physics: v.scrollable ? const ClampingScrollPhysics() : const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: v.columns,
          mainAxisExtent: box.maxHeight / v.visibleRows,
        ),
        itemCount: symbols.length,
        itemBuilder: (_, i) => Padding(
          padding: EdgeInsets.symmetric(
            horizontal: fb.keyGapHorizontalDp,
            vertical: fb.keyGapVerticalDp,
          ),
          child: Material(
            borderRadius: BorderRadius.circular(p.cornerRadiusDp),
            color: p.keyBg,
            child: InkWell(
              onTap: () => c.selectSymbol(symbols[i]),
              borderRadius: BorderRadius.circular(p.cornerRadiusDp),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    symbols[i],
                    style: TextStyle(fontSize: isEmoji ? 24 : 19, color: p.keyText),
                  ),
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
    final fontScale = c.activeFontScale;
    if (_isSpaceKey(key)) {
      return Icon(Icons.space_bar_rounded, color: ink, size: 22 * fontScale);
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
    return Text(
      label,
      style: TextStyle(
        color: isClearIdle ? p.hintText : ink,
        fontSize: (function ? 15 : 21) * fontScale,
        fontWeight: FontWeight.w500,
        height: 1.12,
        letterSpacing: label.length > 1 ? 0.3 : 0,
      ),
    );
  }

  String _semanticLabel(KeySpec key) {
    if (_isSpaceKey(key)) return '空格';
    return switch (key.label) {
      '⌫' => '删除',
      '⇧' => c.isCapsLock ? '关闭大写锁定' : '切换大小写',
      '中/英' => c.english ? '切换到中文' : '切换到英文',
      '↵' when c.settings.inputBehavior.enterFollowsEditorAction => switch (c.hostMetrics.imeAction) {
        'search' => '搜索',
        'send' => '发送',
        'go' => '前往',
        'next' => '下一项',
        'done' => '完成',
        _ => '换行',
      },
      '↵' => '换行',
      _ => c.shift && key.label.length == 1 ? key.label.toUpperCase() : key.label,
    };
  }

  Widget _key(KeySpec key, Rect rect, double width) {
    final accent = key.visual.type == 'accent' || (key.label == '⇧' && c.shift);
    final function = key.visual.type == 'function';
    final ink = accent ? p.accentText : p.keyText;
    final fb = c.settings.feedback;
    return Semantics(
      button: true,
      label: _semanticLabel(key),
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
            child: _buildKeyCapInterior(key, ink, rect),
          ),
        ),
      ),
    );
  }

  Widget _buildKeyCapInterior(KeySpec key, Color ink, Rect rect) {
    final alt = key.alt;
    if (alt == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: _keyContent(key, ink),
          ),
        ),
      );
    }
    final compact = rect.height - 2 * c.settings.feedback.keyGapVerticalDp < 40;
    final capWidth = rect.width - 2 * c.settings.feedback.keyGapHorizontalDp;
    if (_isSpaceKey(key) || (compact && capWidth >= 32)) {
      // Stacking the legend in a shallow landscape row shrinks the main
      // letter below the normal size of the legend itself.
      final inset = capWidth >= 46 ? 6.0 : 4.0;
      return Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            top: compact ? 2 : 3,
            right: inset,
            width: compact ? 8 : 11,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                alt,
                style: TextStyle(
                  fontSize: compact ? 10 : 11,
                  color: p.hintText,
                  fontWeight: FontWeight.w500,
                  height: 1.05,
                ),
              ),
            ),
          ),
          Center(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                inset, 1, compact && capWidth < 46 ? inset + 8 : inset, compact ? 4 : 1,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: _keyContent(key, ink),
              ),
            ),
          ),
        ],
      );
    }
    final isT9 = c.kind == KeyboardKind.t9;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 2, vertical: compact ? 2 : 5),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Expanded(
            flex: 64,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _keyContent(key, ink),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 36,
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  alt,
                  textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.15),
                  style: TextStyle(
                    fontSize: isT9 ? 12 : 11,
                    color: p.hintText.withValues(alpha: 0.9),
                    fontWeight: FontWeight.w500,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScrollableSidebar extends StatefulWidget {
  final ThemePalette palette;
  final EdgeInsets margin;
  final int visibleRows;
  final List<KeyBubbleItem> items;
  final bool isSymbolCategory;
  final int selectedCategory;
  final List<PossibleSyllable> syllables;
  final String? inferred;
  final ValueChanged<KeyAction> onDispatch;

  const _ScrollableSidebar({
    super.key,
    required this.palette,
    required this.margin,
    required this.visibleRows,
    required this.items,
    required this.isSymbolCategory,
    required this.selectedCategory,
    required this.syllables,
    required this.inferred,
    required this.onDispatch,
  });

  @override
  State<_ScrollableSidebar> createState() => _ScrollableSidebarState();
}

class _ScrollableSidebarState extends State<_ScrollableSidebar> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final items = widget.items;
    return Container(
      margin: widget.margin,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: p.functionKeyBg,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
      ),
      child: RawScrollbar(
        controller: _scrollController,
        thumbVisibility: items.length > widget.visibleRows,
        thickness: 2.5,
        radius: const Radius.circular(2),
        mainAxisMargin: 10,
        crossAxisMargin: 2.5,
        thumbColor: p.hintText.withValues(alpha: 0.48),
        child: LayoutBuilder(
          builder: (_, box) => ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.zero,
            physics: const ClampingScrollPhysics(),
            itemExtent: box.maxHeight / widget.visibleRows,
            itemCount: items.length,
            itemBuilder: (_, i) {
              final isSyllableSelected =
                  i < widget.syllables.length && widget.syllables[i].selected;
              final selected =
                  (items[i].action.type == 'select_category' && i == widget.selectedCategory) ||
                      isSyllableSelected;
              final inferred = widget.inferred == items[i].label;
              return Semantics(
                selected: selected,
                hint: inferred ? '当前推断读音' : isSyllableSelected ? '已锁定读音' : null,
                child: InkWell(
                  onTap: () => widget.onDispatch(items[i].action),
                  child: Container(
                    key: inferred ? const Key('t9_inferred') :
                        isSyllableSelected ? const Key('t9_locked') : null,
                    decoration: BoxDecoration(
                      color: isSyllableSelected ? p.accent :
                          selected ? p.keyBg : Colors.transparent,
                      border: inferred ? Border(left: BorderSide(color: p.accent, width: 3)) : null,
                    ),
                    alignment: Alignment.center,
                    padding: EdgeInsets.only(left: inferred ? 1 : 4, right: 4),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        items[i].label,
                        style: TextStyle(
                          color: isSyllableSelected ? p.accentText : p.keyText,
                          fontSize: widget.isSymbolCategory ? 14 : 18.5,
                          fontWeight: selected || inferred ? FontWeight.w700 : FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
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
    final grip = Center(
      child: Icon(
        Icons.drag_handle_rounded,
        size: 16,
        color: p.hintText.withValues(alpha: 0.48),
      ),
    );
    return onLocalDrag != null
        ? GestureDetector(
            key: const Key('floating_drag_handle'),
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (details) => onLocalDrag!(details.delta),
            onPanEnd: (_) => onLocalDragEnd?.call(),
            child: SizedBox.expand(child: grip),
          )
        : Listener(
            key: const Key('floating_drag_handle'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => controller.editor.beginFloatingDrag(),
            onPointerUp: (_) => controller.editor.endFloatingDrag(commit: true),
            onPointerCancel: (_) => controller.editor.endFloatingDrag(commit: false),
            child: SizedBox.expand(child: grip),
          );
  }
}
