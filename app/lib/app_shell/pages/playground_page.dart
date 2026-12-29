import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../ffi/boxime_ffi.dart';
import '../../keyboard/boxime_keyboard_view.dart';
import '../../keyboard/keyboard_controller.dart';
import '../../models/layout.dart';
import '../../models/settings.dart';
import '../../settings/clipboard_store.dart';
import '../../settings/phrase_store.dart';
import '../../settings/settings_store.dart';
import '../../settings/sms_code_store.dart';
import '../simulator_editor.dart';

/// Dedicated input testing page. On Android, focuses a real system TextField so
/// users test the live system Boxime IME directly; an optional embedded preview
/// can be toggled when debugging layouts or running on desktop.
class InputPlaygroundPage extends StatefulWidget {
  final BoximeSettingsStore settingsStore;
  final BoximeClipboardStore clipboardStore;
  final BoximePhraseStore? phraseStore;
  final BoximeSmsCodeStore? smsCodeStore;
  final BoximeBridge? bridge;

  const InputPlaygroundPage({
    super.key,
    required this.settingsStore,
    required this.clipboardStore,
    this.phraseStore,
    this.smsCodeStore,
    this.bridge,
  });

  @override
  State<InputPlaygroundPage> createState() => _InputPlaygroundPageState();
}

class _InputPlaygroundPageState extends State<InputPlaygroundPage> {
  final _systemController = TextEditingController();
  bool _showEmbeddedPreview = !Platform.isAndroid;
  bool _previewLandscape = false;
  SimulatorEditor? _simEditor;
  KeyboardController? _simController;

  void _ensureSimulator() {
    if (_simController != null) return;
    _simEditor = SimulatorEditor(
      () {},
      onDismiss: () => _simController?.showNotice('已收起预览键盘'),
      onOpenSettings: () => Navigator.of(context).maybePop(),
    );
    _simController = KeyboardController(
      widget.bridge ?? BoximeBridge.open(),
      _simEditor!,
      dark: WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
      settingsStore: widget.settingsStore,
      clipboardStore: widget.clipboardStore,
      phraseStore: widget.phraseStore,
      smsCodeStore: widget.smsCodeStore,
      initialMetrics: _metricsFor(_previewLandscape),
    );
  }

  HostDisplayMetrics _metricsFor(bool landscape) => landscape
      ? const HostDisplayMetrics(
          screenWidthDp: 820,
          screenHeightDp: 390,
          isLandscape: true,
          smallestWidthDp: 390,
        )
      : const HostDisplayMetrics(
          screenWidthDp: 412,
          screenHeightDp: 869,
          isLandscape: false,
          smallestWidthDp: 412,
        );

  @override
  void initState() {
    super.initState();
    if (_showEmbeddedPreview) {
      _ensureSimulator();
    }
  }

  @override
  void dispose() {
    _systemController.dispose();
    _simController?.dispose();
    _simEditor?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_showEmbeddedPreview) _ensureSimulator();
    return Scaffold(
      appBar: AppBar(
        title: const Text('输入测试台'),
        actions: [
          TextButton(
            onPressed: () {
              setState(() {
                _showEmbeddedPreview = !_showEmbeddedPreview;
                if (_showEmbeddedPreview) _ensureSimulator();
              });
            },
            child: Text(_showEmbeddedPreview ? '隐藏内置预览' : '内置预览'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          TextField(
            controller: _systemController,
            autofocus: Platform.isAndroid && !_showEmbeddedPreview,
            minLines: 3,
            maxLines: 5,
            decoration: InputDecoration(
              labelText: '系统输入法实测输入框',
              hintText: '点这里直接唤起系统纸箱输入法，实测打字、调大小、悬浮与剪贴板',
              filled: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
              suffixIcon: IconButton(
                tooltip: '清空',
                onPressed: _systemController.clear,
                icon: const Icon(Icons.clear_rounded),
              ),
            ),
          ),
          if (_showEmbeddedPreview && _simController != null) ...[
            const SizedBox(height: 16),
            ListenableBuilder(
              listenable: _simController!,
              builder: (_, _) {
                final c = _simController!;
                final g = c.activeGeometry;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Text('内置预览键盘', style: TextStyle(fontWeight: FontWeight.w700)),
                        const Spacer(),
                        SegmentedButton<bool>(
                          style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(value: false, label: Text('竖屏')),
                            ButtonSegment(value: true, label: Text('横屏')),
                          ],
                          selected: {_previewLandscape},
                          onSelectionChanged: (v) {
                            setState(() => _previewLandscape = v.first);
                            c.updateHostMetrics(_metricsFor(v.first));
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _simEditor,
                      keyboardType: TextInputType.none,
                      showCursor: true,
                      minLines: 2,
                      maxLines: 2,
                      decoration: InputDecoration(
                        hintText: '内置预览输出区',
                        filled: true,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: c.isFloating || c.overlay == KeyboardOverlay.resizeMode
                          ? 420
                          : g.heightDp.clamp(160.0, 520.0),
                      child: BoximeKeyboardView(
                        c,
                        cardRadius: BorderRadius.circular(18),
                        onLocalFloatingDrag: c.isFloating
                            ? (delta) {
                                final rect = g.resolveFloatingRect(
                                  containerWidth: 400,
                                  containerHeight: 420,
                                  isLandscape: c.isLandscape,
                                );
                                final next = g.clampDraggedFloating(
                                  current: rect,
                                  dx: delta.dx,
                                  dy: delta.dy,
                                  containerWidth: 400,
                                  containerHeight: 420,
                                );
                                c.updateActiveGeometry(
                                  (cur) => cur.copyWith(
                                    floatingXFraction: next.xFraction,
                                    floatingYFraction: next.yFraction,
                                    isLandscape: c.isLandscape,
                                  ),
                                  persistImmediately: false,
                                );
                              }
                            : null,
                        onLocalFloatingDragEnd: c.isFloating
                            ? () => unawaited(widget.settingsStore.flush())
                            : null,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Text('Frame 0: ${c.fastUs} µs', style: const TextStyle(fontSize: 12)),
                        const Spacer(),
                        Text(
                          c.kind == KeyboardKind.t9 ? '九键' : c.kind.name,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}
