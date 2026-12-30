import 'dart:async';

import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../settings/handwriting_service.dart';
import 'keyboard_controller.dart';

/// Half-screen and full-screen handwriting input panel powered by Google ML Kit
/// Digital Ink Recognition, with tone-marked pinyin annotations in CandidateBar,
/// ergonomic layout matching standard bottom-row muscle memory, repeating
/// backspace with pressed feedback, and swipe-up clear-all.
class HandwritingPanelView extends StatefulWidget {
  final KeyboardController controller;
  final bool fullScreen;
  final Widget? fullScreenCandidateBar;
  final Widget? fullScreenNavBar;

  const HandwritingPanelView(
    this.controller, {
    super.key,
    this.fullScreen = false,
    this.fullScreenCandidateBar,
    this.fullScreenNavBar,
  });

  @override
  State<HandwritingPanelView> createState() => _HandwritingPanelViewState();
}

class _HandwritingPanelViewState extends State<HandwritingPanelView> {
  static const _defaultSidebarSymbols = ['，', '。', '？', '！', '：', '~', '...'];
  static const _backspaceRepeatDelay = Duration(milliseconds: 360);
  static const _backspaceRepeatInterval = Duration(milliseconds: 68);

  final List<List<HandwritingStrokePoint>> _strokes = [];
  List<HandwritingStrokePoint>? _activeStroke;
  final ScrollController _punctScrollController = ScrollController();
  Timer? _recognizeTimer;
  Timer? _backspaceDelayTimer;
  Timer? _backspaceRepeatTimer;
  bool _backspaceDown = false;
  bool _backspaceRepeating = false;
  bool _backspaceSwipeClear = false;
  bool _backspaceInFlight = false;
  bool _backspaceExhausted = false;
  Offset? _backspaceDownPos;
  int _recognizeSeq = 0;
  Size _canvasSize = const Size(300, 200);
  int _lastClearEpoch = 0;

  KeyboardController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _lastClearEpoch = c.handwritingClearEpoch;
    c.addListener(_onControllerChanged);
    unawaited(c.handwritingService.refreshStatus());
  }

  @override
  void didUpdateWidget(covariant HandwritingPanelView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _lastClearEpoch = widget.controller.handwritingClearEpoch;
    }
  }

  @override
  void dispose() {
    c.removeListener(_onControllerChanged);
    _punctScrollController.dispose();
    _recognizeTimer?.cancel();
    _cancelBackspaceTimers();
    super.dispose();
  }

  void _onControllerChanged() {
    if (c.handwritingClearEpoch != _lastClearEpoch) {
      _lastClearEpoch = c.handwritingClearEpoch;
      _clearInk(clearCandidates: false);
    }
  }

  void _cancelBackspaceTimers() {
    _backspaceDelayTimer?.cancel();
    _backspaceDelayTimer = null;
    _backspaceRepeatTimer?.cancel();
    _backspaceRepeatTimer = null;
  }

  void _clearInk({bool clearCandidates = true}) {
    _recognizeTimer?.cancel();
    _recognizeSeq += 1;
    if (mounted) {
      setState(() {
        _strokes.clear();
        _activeStroke = null;
      });
    } else {
      _strokes.clear();
      _activeStroke = null;
    }
    if (clearCandidates) {
      c.setHandwritingCandidates(const []);
    }
  }

  void _onStrokeStart(Offset localPosition) {
    if (!c.handwritingService.status.ready) return;
    _recognizeTimer?.cancel();
    // When the canvas was already cleared after recognizing the previous character,
    // starting a new stroke auto-commits candidate #0 in persistent handwriting so
    // the user can write character after character uninterrupted.
    if (_strokes.isEmpty && c.handwritingCandidates.isNotEmpty) {
      c.prepareNextHandwritingStroke();
    }
    final pt = HandwritingStrokePoint(
      localPosition.dx,
      localPosition.dy,
      DateTime.now().millisecondsSinceEpoch,
    );
    final stroke = <HandwritingStrokePoint>[pt];
    setState(() {
      _activeStroke = stroke;
      _strokes.add(stroke);
    });
  }

  void _onStrokeUpdate(Offset localPosition) {
    final active = _activeStroke;
    if (active == null) return;
    final prev = active.last;
    final dx = localPosition.dx - prev.x;
    final dy = localPosition.dy - prev.y;
    if (dx * dx + dy * dy < 2.25) return;
    setState(() {
      active.add(
        HandwritingStrokePoint(
          localPosition.dx,
          localPosition.dy,
          DateTime.now().millisecondsSinceEpoch,
        ),
      );
    });
  }

  void _onStrokeEnd() {
    if (_activeStroke == null) return;
    _activeStroke = null;
    if (!c.settings.handwriting.autoRecognize) return;
    _scheduleRecognize();
  }

  void _scheduleRecognize() {
    _recognizeTimer?.cancel();
    final delay = Duration(milliseconds: c.settings.handwriting.recognitionDelayMs);
    _recognizeTimer = Timer(delay, _runRecognize);
  }

  Future<void> _runRecognize() async {
    if (_strokes.isEmpty) return;
    final seq = ++_recognizeSeq;
    final snapshotStrokes = [
      for (final s in _strokes) List<HandwritingStrokePoint>.unmodifiable(s),
    ];
    final results = await c.handwritingService.recognize(
      strokes: snapshotStrokes,
      width: _canvasSize.width,
      height: _canvasSize.height,
    );
    if (!mounted || seq != _recognizeSeq) return;
    c.setHandwritingCandidates(results);
    // Clear ink strokes right after recognition settles while KEEPING the
    // CandidateBar intact so the user can immediately write the next character.
    if (results.isNotEmpty && _activeStroke == null) {
      setState(() {
        _strokes.clear();
      });
    }
  }

  Future<void> _onBackspaceAction({required bool first}) async {
    if (_strokes.isNotEmpty) {
      c.editor.performHaptic();
      setState(() {
        _strokes.removeLast();
        _activeStroke = null;
      });
      if (_strokes.isEmpty) {
        c.setHandwritingCandidates(const []);
      } else {
        _scheduleRecognize();
      }
      return;
    }
    if (c.handwritingCandidates.isNotEmpty) {
      c.editor.performHaptic();
      c.setHandwritingCandidates(const []);
      return;
    }
    if (_backspaceInFlight || _backspaceExhausted) return;
    _backspaceInFlight = true;
    try {
      final res = await c.backspaceStep(giveHapticOnEmpty: first);
      if (!res.deleted || !res.hasMore) {
        _backspaceExhausted = true;
        _backspaceRepeatTimer?.cancel();
        _backspaceRepeatTimer = null;
      }
    } finally {
      _backspaceInFlight = false;
    }
  }

  void _onBackspaceDown(PointerDownEvent e) {
    setState(() => _backspaceDown = true);
    _backspaceDownPos = e.position;
    _backspaceRepeating = false;
    _backspaceSwipeClear = false;
    _backspaceInFlight = false;
    _backspaceExhausted = false;
    _cancelBackspaceTimers();
    _backspaceDelayTimer = Timer(_backspaceRepeatDelay, () {
      if (!mounted || _backspaceSwipeClear) return;
      _backspaceRepeating = true;
      unawaited(_onBackspaceAction(first: true));
      _backspaceRepeatTimer = Timer.periodic(_backspaceRepeatInterval, (_) {
        if (!mounted || _backspaceExhausted) {
          _cancelBackspaceTimers();
          return;
        }
        unawaited(_onBackspaceAction(first: false));
      });
    });
  }

  void _onBackspaceMove(PointerMoveEvent e) {
    if (_backspaceRepeating || _backspaceDownPos == null) return;
    final delta = e.position - _backspaceDownPos!;
    if (-delta.dy > 34 && delta.dx.abs() < (-delta.dy) * 1.4) {
      if (!_backspaceSwipeClear) {
        setState(() => _backspaceSwipeClear = true);
        _cancelBackspaceTimers();
        c.editor.performHaptic();
        c.showNotice('松手清空整个输入框');
      }
    } else if (_backspaceSwipeClear && -delta.dy < 16) {
      setState(() => _backspaceSwipeClear = false);
    }
  }

  void _onBackspaceUp({bool cancel = false}) {
    _cancelBackspaceTimers();
    final swipeClear = _backspaceSwipeClear;
    final repeated = _backspaceRepeating;
    if (mounted) {
      setState(() {
        _backspaceDown = false;
        _backspaceSwipeClear = false;
      });
    } else {
      _backspaceDown = false;
      _backspaceSwipeClear = false;
    }
    _backspaceRepeating = false;
    _backspaceDownPos = null;
    if (cancel || repeated) return;
    if (swipeClear) {
      _clearInk();
      c.clearEntireInputField();
    } else {
      unawaited(_onBackspaceAction(first: true));
    }
  }

  List<String> _sidebarSymbols() {
    final raw = c.preferences.t9SidebarSymbols;
    final base = (raw == null || raw.isEmpty) ? _defaultSidebarSymbols : raw;
    if (!c.settings.inputBehavior.halfWidthPunctuation) return base;
    return [
      for (final s in base)
        switch (s) {
          '，' => ',',
          '。' => '.',
          '！' => '!',
          '？' => '?',
          '：' => ':',
          _ => s,
        },
    ];
  }

  Color _strokeColor(ThemePalette p) {
    final custom = c.settings.handwriting.strokeColorArgb;
    return custom == 0 ? p.accent : Color(custom);
  }

  Widget _buildCanvas({required bool transparent}) {
    final p = c.palette;
    final status = c.handwritingService.status;
    final hw = c.settings.handwriting;
    return LayoutBuilder(
      builder: (_, box) {
        _canvasSize = Size(
          box.maxWidth.isFinite && box.maxWidth > 0 ? box.maxWidth : 300,
          box.maxHeight.isFinite && box.maxHeight > 0 ? box.maxHeight : 200,
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            Listener(
              key: const Key('handwriting_ink_canvas'),
              behavior: HitTestBehavior.opaque,
              onPointerDown: (e) => _onStrokeStart(e.localPosition),
              onPointerMove: (e) => _onStrokeUpdate(e.localPosition),
              onPointerUp: (_) => _onStrokeEnd(),
              onPointerCancel: (_) => _onStrokeEnd(),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: transparent ? Colors.transparent : p.keyBg,
                  borderRadius: transparent ? null : BorderRadius.circular(p.cornerRadiusDp),
                ),
                child: CustomPaint(
                  painter: _InkCanvasPainter(
                    strokes: _strokes,
                    strokeColor: _strokeColor(p),
                    strokeWidth: hw.strokeWidthDp,
                  ),
                  child: _strokes.isEmpty && status.ready
                      ? Center(
                          child: IgnorePointer(
                            child: Text(
                              c.handwritingTemporary ? '手写找字' : '在此手写',
                              style: TextStyle(
                                color: transparent
                                    ? p.keyText.withValues(alpha: 0.50)
                                    : p.hintText.withValues(alpha: 0.55),
                                fontSize: 16,
                                fontWeight: FontWeight.w500,
                                letterSpacing: 1.0,
                                shadows: transparent
                                    ? [
                                        Shadow(
                                          color: Colors.black.withValues(alpha: 0.35),
                                          blurRadius: 6,
                                        ),
                                      ]
                                    : null,
                              ),
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
            if (_strokes.isNotEmpty)
              Positioned(
                right: 10,
                bottom: transparent ? 10 : null,
                top: transparent ? null : 8,
                child: Material(
                  key: const Key('hw_clear_ink_btn'),
                  color: p.functionKeyBg.withValues(alpha: transparent ? 0.90 : 0.85),
                  borderRadius: BorderRadius.circular(14),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () {
                      c.editor.performHaptic();
                      _clearInk();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.refresh_rounded, size: 14, color: p.hintText),
                          const SizedBox(width: 3),
                          Text('重画', style: TextStyle(color: p.keyText, fontSize: 12)),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (!status.ready)
              Center(
                child: Container(
                  margin: const EdgeInsets.all(14),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: p.keyboardBg.withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: p.keyShadow.withValues(alpha: 0.6)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        status.downloading
                            ? '正在下载 Google 中文手写模型…'
                            : '尚未安装 Google 中文手写模型（约 20 MB）',
                        style: TextStyle(
                          color: p.keyText,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      if (status.error != null && status.error!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          status.error!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.hintText, fontSize: 11),
                          textAlign: TextAlign.center,
                        ),
                      ],
                      const SizedBox(height: 8),
                      if (status.downloading)
                        SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: p.accent),
                        )
                      else
                        FilledButton.tonal(
                          key: const Key('handwriting_download_btn'),
                          onPressed: () => unawaited(c.handwritingService.downloadModel()),
                          child: const Text('立即下载模型'),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _funcKey({
    Key? key,
    required Widget child,
    VoidCallback? onTap,
    bool accent = false,
    bool normal = false,
    bool isBackspace = false,
  }) {
    final p = c.palette;
    final fb = c.settings.feedback;
    final pressed = isBackspace && _backspaceDown;
    final bg = pressed
        ? (_backspaceSwipeClear ? p.accent : p.keyPressed)
        : accent
            ? p.accent
            : normal
                ? p.keyBg
                : p.functionKeyBg;
    final decoration = BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(p.cornerRadiusDp),
      border: fb.keyBorderStroke
          ? Border.all(color: p.keyShadow.withValues(alpha: 0.65), width: 0.9)
          : null,
      boxShadow: pressed || p.elevationDp == 0
          ? null
          : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))],
    );
    if (isBackspace) {
      return Listener(
        key: key,
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onBackspaceDown,
        onPointerMove: _onBackspaceMove,
        onPointerUp: (_) => _onBackspaceUp(),
        onPointerCancel: (_) => _onBackspaceUp(cancel: true),
        child: Container(
          margin: EdgeInsets.symmetric(
            horizontal: fb.keyGapHorizontalDp,
            vertical: fb.keyGapVerticalDp,
          ),
          decoration: decoration,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _backspaceSwipeClear
                  ? Text(
                      '清空',
                      style: TextStyle(
                        color: p.accentText,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    )
                  : child,
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: fb.keyGapHorizontalDp,
        vertical: fb.keyGapVerticalDp,
      ),
      child: Material(
        key: key,
        color: bg,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
        child: InkWell(
          borderRadius: BorderRadius.circular(p.cornerRadiusDp),
          onTap: () {
            c.editor.performHaptic();
            onTap?.call();
          },
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(fit: BoxFit.scaleDown, child: child),
            ),
          ),
        ),
      ),
    );
  }

  IconData _enterIcon() {
    if (!c.settings.inputBehavior.enterFollowsEditorAction) {
      return Icons.keyboard_return_rounded;
    }
    return switch (c.hostMetrics.imeAction) {
      'search' => Icons.search_rounded,
      'send' => Icons.send_rounded,
      'go' => Icons.arrow_forward_rounded,
      'next' => Icons.keyboard_tab_rounded,
      'done' => Icons.check_rounded,
      _ => Icons.keyboard_return_rounded,
    };
  }

  void _handleEnter() {
    if (c.handwritingCandidates.isNotEmpty) {
      c.commitHandwritingCandidate(0);
    } else {
      if (_strokes.isNotEmpty) _clearInk(clearCandidates: false);
      if (c.settings.inputBehavior.enterFollowsEditorAction) {
        c.editor.performEditorAction();
      } else {
        c.editor.commitText('\n');
      }
    }
  }

  Widget _buildLangBadge(ThemePalette p) {
    return Text.rich(
      TextSpan(children: [
        TextSpan(
          text: '中',
          style: TextStyle(
            color: c.english ? p.hintText : p.keyText,
            fontSize: c.english ? 12.5 : 15,
            fontWeight: c.english ? FontWeight.w400 : FontWeight.w700,
          ),
        ),
        TextSpan(
          text: '/',
          style: TextStyle(color: p.hintText, fontSize: 12.5),
        ),
        TextSpan(
          text: '英',
          style: TextStyle(
            color: c.english ? p.accent : p.hintText,
            fontSize: c.english ? 15 : 12.5,
            fontWeight: c.english ? FontWeight.w700 : FontWeight.w400,
          ),
        ),
      ]),
    );
  }

  /// Unified 6-key bottom row shared by half-screen and full-screen handwriting
  /// so thumb muscle memory never shifts when toggling modes.
  Widget _buildBottomRow(ThemePalette p) {
    final isTemp = c.handwritingTemporary;
    return Row(
      children: [
        Expanded(
          flex: 15,
          child: isTemp
              ? _funcKey(
                  key: const Key('hw_temp_back_btn'),
                  child: Text('返回', style: TextStyle(color: p.keyText, fontSize: 14.5)),
                  onTap: c.popLayout,
                )
              : _funcKey(
                  child: Text('符号', style: TextStyle(color: p.keyText, fontSize: 14.5)),
                  onTap: () => c.switchLayout(KeyboardKind.symbol),
                ),
        ),
        Expanded(
          flex: 16,
          child: _funcKey(
            child: _buildLangBadge(p),
            onTap: () => c.dispatch(const KeyAction('schema_switch')),
          ),
        ),
        Expanded(
          flex: 22,
          child: _funcKey(
            normal: true,
            child: Icon(Icons.space_bar_rounded, color: p.keyText, size: 21),
            onTap: () => c.commitHandwritingText(' '),
          ),
        ),
        Expanded(
          flex: 16,
          child: _funcKey(
            key: const Key('hw_toggle_fullscreen_btn'),
            child: Text(
              '半/全',
              style: TextStyle(
                color: widget.fullScreen ? p.accent : p.keyText,
                fontSize: 14.5,
                fontWeight: widget.fullScreen ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
            onTap: c.toggleHandwritingFullScreen,
          ),
        ),
        Expanded(
          flex: 15,
          child: _funcKey(
            child: Text('123', style: TextStyle(color: p.keyText, fontSize: 14.5)),
            onTap: () => c.switchLayout(KeyboardKind.number),
          ),
        ),
        Expanded(
          flex: 16,
          child: _funcKey(
            accent: true,
            child: Icon(_enterIcon(), color: p.accentText, size: 22),
            onTap: _handleEnter,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = c.palette;
    final fb = c.settings.feedback;
    final symbols = _sidebarSymbols();
    if (widget.fullScreen) {
      return Column(
        children: [
          Expanded(child: _buildCanvas(transparent: true)),
          Container(
            decoration: BoxDecoration(
              color: p.keyboardBg,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.fullScreenCandidateBar != null) widget.fullScreenCandidateBar!,
                // Row 0: scrollable horizontal punctuation keys + fixed Backspace on right
                SizedBox(
                  height: 48,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Row(
                      children: [
                        Expanded(
                          child: ListView.separated(
                            padding: EdgeInsets.symmetric(
                              horizontal: fb.keyGapHorizontalDp,
                              vertical: fb.keyGapVerticalDp,
                            ),
                            scrollDirection: Axis.horizontal,
                            physics: const ClampingScrollPhysics(),
                            itemCount: symbols.length,
                            separatorBuilder: (_, _) => SizedBox(width: fb.keyGapHorizontalDp * 2),
                            itemBuilder: (_, i) => Material(
                              color: p.functionKeyBg,
                              borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                                onTap: () {
                                  c.editor.performHaptic();
                                  c.commitHandwritingText(symbols[i]);
                                },
                                child: Container(
                                  constraints: const BoxConstraints(minWidth: 48),
                                  alignment: Alignment.center,
                                  padding: const EdgeInsets.symmetric(horizontal: 10),
                                  child: Text(
                                    symbols[i],
                                    style: TextStyle(color: p.keyText, fontSize: 17),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 64,
                          child: _funcKey(
                            key: const Key('hw_backspace_btn'),
                            isBackspace: true,
                            child: Icon(Icons.backspace_outlined, color: p.keyText, size: 21),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Row 1: unified 6-key bottom row
                SizedBox(
                  height: 50,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _buildBottomRow(p),
                  ),
                ),
                const SizedBox(height: 2),
                if (widget.fullScreenNavBar != null) widget.fullScreenNavBar!,
              ],
            ),
          ),
        ],
      );
    }

    // Half-screen handwriting layout: generous ~82% writing pad on left,
    // Backspace + scrollable punctuation strip on right, unified 6-key bottom row.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Column(
        children: [
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Expanded(
                  flex: 82,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: fb.keyGapHorizontalDp,
                      vertical: fb.keyGapVerticalDp,
                    ),
                    child: _buildCanvas(transparent: false),
                  ),
                ),
                Expanded(
                  flex: 18,
                  child: Column(
                    children: [
                      Expanded(
                        flex: 1,
                        child: _funcKey(
                          key: const Key('hw_backspace_btn'),
                          isBackspace: true,
                          child: Icon(Icons.backspace_outlined, color: p.keyText, size: 22),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Container(
                          margin: EdgeInsets.symmetric(
                            horizontal: fb.keyGapHorizontalDp,
                            vertical: fb.keyGapVerticalDp,
                          ),
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            color: p.functionKeyBg,
                            borderRadius: BorderRadius.circular(p.cornerRadiusDp),
                          ),
                          child: RawScrollbar(
                            controller: _punctScrollController,
                            thumbVisibility: symbols.length > 2,
                            thickness: 2.5,
                            radius: const Radius.circular(2),
                            mainAxisMargin: 8,
                            crossAxisMargin: 2.5,
                            thumbColor: p.hintText.withValues(alpha: 0.45),
                            child: LayoutBuilder(
                              builder: (_, box) => ListView.builder(
                                controller: _punctScrollController,
                                padding: EdgeInsets.zero,
                                physics: const ClampingScrollPhysics(),
                                itemExtent: (box.maxHeight / 2.4).clamp(32.0, 58.0),
                                itemCount: symbols.length,
                                itemBuilder: (_, i) => InkWell(
                                  onTap: () {
                                    c.editor.performHaptic();
                                    c.commitHandwritingText(symbols[i]);
                                  },
                                  child: Center(
                                    child: Text(
                                      symbols[i],
                                      style: TextStyle(color: p.keyText, fontSize: 18),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 1,
            child: _buildBottomRow(p),
          ),
        ],
      ),
    );
  }
}

class _InkCanvasPainter extends CustomPainter {
  final List<List<HandwritingStrokePoint>> strokes;
  final Color strokeColor;
  final double strokeWidth;

  _InkCanvasPainter({
    required this.strokes,
    required this.strokeColor,
    required this.strokeWidth,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = strokeColor
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    for (final stroke in strokes) {
      if (stroke.isEmpty) continue;
      if (stroke.length == 1) {
        canvas.drawCircle(
          Offset(stroke[0].x, stroke[0].y),
          strokeWidth * 0.5,
          Paint()..color = strokeColor,
        );
        continue;
      }
      final path = Path()..moveTo(stroke[0].x, stroke[0].y);
      for (var i = 1; i < stroke.length - 1; i++) {
        final p0 = stroke[i];
        final p1 = stroke[i + 1];
        path.quadraticBezierTo(p0.x, p0.y, (p0.x + p1.x) / 2, (p0.y + p1.y) / 2);
      }
      final last = stroke.last;
      path.lineTo(last.x, last.y);
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _InkCanvasPainter old) => true;
}
