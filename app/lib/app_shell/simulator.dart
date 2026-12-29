import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ffi/boxime_ffi.dart';
import '../keyboard/boxime_keyboard_view.dart';
import '../keyboard/keyboard_controller.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import '../settings/settings_store.dart';
import 'simulator_editor.dart';

const _setupChannel = MethodChannel('com.boxime.ime/setup');

class BoximeApp extends StatefulWidget {
  final BoximeBridge? bridge;
  final BoximeSettingsStore? settingsStore;
  const BoximeApp({super.key, this.bridge, this.settingsStore});

  @override
  State<BoximeApp> createState() => _BoximeAppState();
}

class _BoximeAppState extends State<BoximeApp> with WidgetsBindingObserver {
  late final BoximeSettingsStore _store;
  late final bool _ownsStore;
  late final SimulatorEditor editor;
  late final KeyboardController c;
  bool _previewLandscape = false;
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsStore = widget.settingsStore == null;
    _store = widget.settingsStore ?? BoximeSettingsStore();
    editor = SimulatorEditor(
      () => c.selectChineseSlot(c.chineseSlot == KeyboardKind.t9 ? KeyboardKind.qwerty : KeyboardKind.t9),
      onDismiss: () => c.showNotice('已收起键盘（模拟器预览）'),
      onOpenSettings: _openMobileSettingsSheet,
    );
    c = KeyboardController(
      widget.bridge ?? BoximeBridge.open(),
      editor,
      dark: WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
      settingsStore: _store,
      initialMetrics: _metricsForOrientation(false),
    );
    unawaited(_store.initialize());
  }

  HostDisplayMetrics _metricsForOrientation(bool landscape) {
    return landscape
        ? const HostDisplayMetrics(
            screenWidthDp: 820,
            screenHeightDp: 390,
            isLandscape: true,
            smallestWidthDp: 390,
          )
        : const HostDisplayMetrics(
            screenWidthDp: 412,
            screenHeightDp: 915,
            isLandscape: false,
            smallestWidthDp: 412,
          );
  }

  void _setPreviewOrientation(bool landscape) {
    if (_previewLandscape == landscape) return;
    setState(() => _previewLandscape = landscape);
    c.updateHostMetrics(_metricsForOrientation(landscape));
  }

  void _openMobileSettingsSheet() {
    final ctx = _scaffoldKey.currentContext;
    if (ctx == null) return;
    showModalBottomSheet<void>(
      context: ctx,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SingleChildScrollView(
        child: ListenableBuilder(listenable: c, builder: (_, _) => _Settings(c)),
      ),
    );
  }

  @override
  void didChangePlatformBrightness() {
    c.setPlatformBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.dispose();
    editor.dispose();
    if (_ownsStore) _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: c,
        builder: (_, _) {
          final p = c.palette;
          final scheme = ColorScheme.fromSeed(
            seedColor: p.accent,
            brightness: c.dark ? Brightness.dark : Brightness.light,
            surface: p.keyBg,
            onSurface: p.keyText,
          );
          final canvas = Color.lerp(p.keyboardBg, p.keyBg, 0.56)!;
          return MaterialApp(
            title: 'Boxime',
            debugShowCheckedModeBanner: false,
            theme: ThemeData(
              colorScheme: scheme,
              scaffoldBackgroundColor: canvas,
              dividerColor: p.keyShadow.withValues(alpha: 0.45),
            ),
            home: Scaffold(
              key: _scaffoldKey,
              body: SafeArea(
                child: LayoutBuilder(builder: (context, box) {
                  final wide = box.maxWidth >= 870;
                  final pad = wide ? 32.0 : 12.0;
                  return Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(pad, 18, pad, 22),
                        child: Column(children: [
                          Row(children: [
                            Container(
                              height: 42,
                              width: 42,
                              decoration: BoxDecoration(
                                color: p.accent,
                                borderRadius: BorderRadius.circular(13),
                              ),
                              child: Icon(Icons.keyboard_alt_outlined, color: p.accentText),
                            ),
                            const SizedBox(width: 12),
                            const Text(
                              'Boxime',
                              style: TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -1,
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              tooltip: c.dark ? '切换浅色' : '切换深色',
                              onPressed: () => c.appearance(c.style, !c.dark),
                              icon: Icon(
                                c.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                              ),
                            ),
                            if (!wide)
                              IconButton(
                                tooltip: '设置',
                                onPressed: _openMobileSettingsSheet,
                                icon: const Icon(Icons.tune_rounded),
                              ),
                          ]),
                          SizedBox(height: wide ? 26 : 14),
                          if (Platform.isAndroid) ...[
                            Material(
                              color: p.keyBg,
                              borderRadius: BorderRadius.circular(16),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                child: Row(children: [
                                  Expanded(
                                    child: FilledButton.icon(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: p.accent,
                                        foregroundColor: p.accentText,
                                      ),
                                      onPressed: () =>
                                          _setupChannel.invokeMethod<void>('openImeSettings'),
                                      icon: const Icon(Icons.settings_outlined, size: 18),
                                      label: const Text('启用输入法'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: () =>
                                          _setupChannel.invokeMethod<void>('showImePicker'),
                                      icon: const Icon(Icons.keyboard_alt_outlined, size: 18),
                                      label: const Text('切换 Boxime'),
                                    ),
                                  ),
                                ]),
                              ),
                            ),
                            const SizedBox(height: 14),
                          ],
                          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(flex: 6, child: _simulator()),
                            if (wide) ...[
                              const SizedBox(width: 24),
                              Expanded(flex: 4, child: _Settings(c)),
                            ],
                          ]),
                        ]),
                      ),
                    ),
                  );
                }),
              ),
            ),
          );
        },
      );

  Widget _simulator() {
    final p = c.palette;
    final g = c.activeGeometry;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Text('模拟器', style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
        const SizedBox(width: 10),
        SegmentedButton<bool>(
          style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment<bool>(value: false, label: Text('竖屏')),
            ButtonSegment<bool>(value: true, label: Text('横屏')),
          ],
          selected: {_previewLandscape},
          onSelectionChanged: (values) => _setPreviewOrientation(values.first),
        ),
        const Spacer(),
        Icon(Icons.circle, size: 8, color: c.isPreview ? p.accent : Colors.green),
        const SizedBox(width: 7),
        Text(
          c.isPreview ? '预览引擎' : 'Rust FFI',
          style: TextStyle(fontSize: 13, color: p.hintText),
        ),
      ]),
      const SizedBox(height: 12),
      TextField(
        controller: editor,
        keyboardType: TextInputType.none,
        showCursor: true,
        minLines: 2,
        maxLines: 3,
        style: const TextStyle(fontSize: 19),
        onTap: () {
          if (c.snapshot.rawInput.isNotEmpty) c.resetSession(clearEditorComposing: true);
        },
        decoration: InputDecoration(
          filled: true,
          fillColor: p.keyBg,
          border: OutlineInputBorder(
            borderSide: BorderSide.none,
            borderRadius: BorderRadius.circular(18),
          ),
          contentPadding: const EdgeInsets.all(16),
          hintText: '试试输入 nihao 或 64426',
          hintStyle: TextStyle(fontSize: 16, color: p.hintText.withValues(alpha: 0.72)),
          suffixIcon: IconButton(
            tooltip: '清空文本',
            icon: const Icon(Icons.clear_rounded, size: 19),
            onPressed: () {
              editor.clear();
              c.resetSession();
            },
          ),
        ),
      ),
      const SizedBox(height: 12),
      DecoratedBox(
        decoration: BoxDecoration(color: p.keyboardBg, borderRadius: BorderRadius.circular(14)),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Row(children: [
            for (final (kind, label) in const [
              (KeyboardKind.t9, '九键'),
              (KeyboardKind.qwerty, '26键'),
              (KeyboardKind.number, '数字'),
              (KeyboardKind.symbol, '符号'),
            ])
              Expanded(
                child: Material(
                  color: c.kind == kind ? p.keyBg : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    onTap: () => c.switchLayout(kind),
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      height: 36,
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            style: TextStyle(
                              fontWeight: c.kind == kind ? FontWeight.w700 : FontWeight.w500,
                              color: c.kind == kind ? p.keyText : p.hintText,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 10),
      _SimulatorKeyboardStage(controller: c, geometry: g),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        child: Row(children: [
          Icon(Icons.speed_rounded, size: 18, color: p.hintText),
          const SizedBox(width: 8),
          Text('Frame 0   ${c.fastUs} µs', style: TextStyle(color: p.hintText, fontSize: 13)),
          const Spacer(),
          Text(
            'Frame 1   ${c.snapshot.stage == "ai_refined_frame1" ? "${c.snapshot.latencyUs} µs" : "—"}',
            style: TextStyle(color: p.hintText, fontSize: 13),
          ),
        ]),
      ),
    ]);
  }
}

class _SimulatorKeyboardStage extends StatelessWidget {
  final KeyboardController controller;
  final OrientationGeometry geometry;

  const _SimulatorKeyboardStage({
    required this.controller,
    required this.geometry,
  });

  @override
  Widget build(BuildContext context) {
    final p = controller.palette;
    final editing = controller.overlay == KeyboardOverlay.resizeMode;
    final floating = controller.isFloating;

    if (floating) {
      final stageH = controller.isLandscape ? 360.0 : 440.0;
      return Container(
        height: stageH,
        clipBehavior: Clip.hardEdge,
        decoration: BoxDecoration(
          color: p.keyBg.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: p.keyShadow.withValues(alpha: 0.5)),
        ),
        child: LayoutBuilder(
          builder: (_, box) {
            if (editing) {
              return BoximeKeyboardView(controller);
            }
            final rect = geometry.resolveFloatingRect(
              containerWidth: box.maxWidth,
              containerHeight: box.maxHeight,
              isLandscape: controller.isLandscape,
            );
            return Stack(
              children: [
                Positioned(
                  left: 12,
                  top: 10,
                  child: Text(
                    controller.isLandscape ? '横屏悬浮卡片预览 · 可拖动底部把手' : '悬浮键盘预览 · 可拖动底部把手',
                    style: TextStyle(fontSize: 12, color: p.hintText),
                  ),
                ),
                Positioned.fromRect(
                  rect: rect,
                  child: BoximeKeyboardView(
                    controller,
                    onLocalFloatingDrag: (delta) {
                      final next = geometry.clampDraggedFloating(
                        current: rect,
                        dx: delta.dx,
                        dy: delta.dy,
                        containerWidth: box.maxWidth,
                        containerHeight: box.maxHeight,
                      );
                      controller.updateActiveGeometry(
                        (cur) => cur.copyWith(
                          floatingXFraction: next.xFraction,
                          floatingYFraction: next.yFraction,
                          isLandscape: controller.isLandscape,
                        ),
                        persistImmediately: false,
                      );
                    },
                    onLocalFloatingDragEnd: () => unawaited(controller.settingsStore.flush()),
                  ),
                ),
              ],
            );
          },
        ),
      );
    }

    if (editing) {
      final stageH = controller.isLandscape ? 380.0 : 480.0;
      return Container(
        height: stageH,
        decoration: BoxDecoration(
          color: p.keyBg.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: p.keyShadow.withValues(alpha: 0.4)),
        ),
        child: BoximeKeyboardView(controller, cardRadius: BorderRadius.circular(18)),
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: geometry.bottomOffsetDp),
      child: SizedBox(
        height: geometry.heightDp,
        child: BoximeKeyboardView(controller, cardRadius: BorderRadius.circular(18)),
      ),
    );
  }
}

class _Settings extends StatelessWidget {
  final KeyboardController c;
  const _Settings(this.c);

  @override
  Widget build(BuildContext context) {
    final p = c.palette;
    final prefs = c.preferences;
    final s = c.settings;
    final g = c.activeGeometry;

    Widget title(String label) => Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 7),
          child: Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        );
    Widget toggle(String label, bool value, ValueChanged<bool> change) => SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(label),
          value: value,
          onChanged: change,
        );
    Widget status(String name, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Text(name),
            const Spacer(),
            Flexible(
              child: Text(
                value,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.hintText),
              ),
            ),
          ]),
        );

    return Material(
      color: p.keyBg,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(
            children: [
              const Text('设置', style: TextStyle(fontSize: 21, fontWeight: FontWeight.bold)),
              const Spacer(),
              Text(
                '实时热同步',
                style: TextStyle(fontSize: 12, color: p.accent, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          title('外观与主题'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (style, name) in const [
              (ThemeStyle.craft, '纸箱质感'),
              (ThemeStyle.classicCrisp, '经典利落'),
              (ThemeStyle.dynamic, '动态取色'),
            ])
              ChoiceChip(
                showCheckmark: false,
                label: Text(name),
                selected: c.style == style,
                selectedColor: p.accent,
                labelStyle: TextStyle(fontSize: 13, color: c.style == style ? p.accentText : p.keyText),
                onSelected: (_) => c.setThemeStyle(style),
              ),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final mode in BoximeThemeMode.values)
              ChoiceChip(
                showCheckmark: false,
                label: Text(mode.label),
                selected: s.darkMode == mode,
                selectedColor: p.accent,
                labelStyle:
                    TextStyle(fontSize: 12.5, color: s.darkMode == mode ? p.accentText : p.keyText),
                onSelected: (_) => c.setThemeMode(mode),
              ),
          ]),
          const Divider(),
          title('键盘形态与尺寸'),
          toggle(
            '横屏自动切换悬浮键盘',
            s.geometry.landscape.floatingAutoLandscape,
            c.setLandscapeAutoFloating,
          ),
          status(
            c.isLandscape ? '横屏当前尺寸' : '竖屏当前尺寸',
            c.isFloating
                ? '悬浮 · 高 ${g.floatingHeightDp.round()}dp'
                : '高 ${g.heightDp.round()}dp · 宽 ${(g.widthFraction * 100).round()}% · 底 ${g.bottomOffsetDp.round()}dp',
          ),
          Wrap(spacing: 8, runSpacing: 6, children: [
            OutlinedButton.icon(
              onPressed: c.enterResizeMode,
              icon: const Icon(Icons.aspect_ratio_rounded, size: 16),
              label: const Text('调整键盘大小'),
            ),
            OutlinedButton.icon(
              onPressed: c.toggleFloating,
              icon: Icon(
                c.isFloating ? Icons.dock_rounded : Icons.picture_in_picture_alt_rounded,
                size: 16,
              ),
              label: Text(c.isFloating ? '恢复停靠' : '切换悬浮'),
            ),
            TextButton(
              onPressed: c.resetActiveGeometry,
              child: const Text('恢复默认'),
            ),
          ]),
          const Divider(),
          title('空闲工具栏'),
          toggle(
            '显示右侧收起键盘按钮',
            s.toolbar.showDismissButton,
            (v) => c.settingsStore.update(
              (cur) => cur.copyWith(toolbar: cur.toolbar.copyWith(showDismissButton: v)),
            ),
          ),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(
              onPressed: c.openToolbarCustomize,
              icon: const Icon(Icons.reorder_rounded, size: 16),
              label: Text('自定义工具栏 (${s.toolbar.pinnedTools.length})'),
            ),
            TextButton(
              onPressed: c.resetToolbar,
              child: const Text('恢复默认'),
            ),
          ]),
          const Divider(),
          title('底行按键'),
          toggle('互换 中/英 与 123', prefs.schemaSwitchOnRight,
              (v) => c.customize(prefs.copyWith(right: v))),
          toggle('显示句号键', prefs.showDot, (v) => c.customize(prefs.copyWith(dot: v))),
          toggle('显示逗号键', prefs.showComma, (v) => c.customize(prefs.copyWith(comma: v))),
          const Divider(),
          title('输入引擎'),
          status('中文主槽', c.chineseSlot == KeyboardKind.t9 ? '九键拼音' : '26键全拼'),
          status('当前语言', c.english ? '英文（固定槽）' : '中文'),
          status(
            'AI / NPU',
            c.isPreview
                ? '预览模式'
                : (c.snapshot.backendTag == 'idle' || c.snapshot.backendTag == 'decoder'
                    ? '未加载模型（本地解码）'
                    : c.snapshot.backendTag),
          ),
        ]),
      ),
    );
  }
}
