import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ffi/boxime_ffi.dart';
import '../models/custom_theme.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/phrase_store.dart';
import '../settings/settings_store.dart';
import '../settings/sms_code_store.dart';
import 'pages/appearance_page.dart';
import 'pages/backup_diagnostics_page.dart';
import 'pages/clipboard_page.dart';
import 'pages/feedback_gesture_page.dart';
import 'pages/input_engine_page.dart';
import 'pages/key_mapping_page.dart';
import 'pages/layout_size_page.dart';
import 'pages/playground_page.dart';
import 'pages/sms_code_page.dart';
import 'pages/toolbar_nav_page.dart';

const _setupChannel = MethodChannel('com.boxime.ime/setup');

class BoximeApp extends StatefulWidget {
  final BoximeBridge? bridge;
  final BoximeSettingsStore? settingsStore;
  final BoximeClipboardStore? clipboardStore;
  final BoximePhraseStore? phraseStore;
  final BoximeSmsCodeStore? smsCodeStore;

  const BoximeApp({
    super.key,
    this.bridge,
    this.settingsStore,
    this.clipboardStore,
    this.phraseStore,
    this.smsCodeStore,
  });

  @override
  State<BoximeApp> createState() => _BoximeAppState();
}

class _BoximeAppState extends State<BoximeApp> with WidgetsBindingObserver {
  late final BoximeSettingsStore _store;
  late final bool _ownsStore;
  late final BoximeClipboardStore _clipboardStore;
  late final bool _ownsClipboardStore;
  late final BoximePhraseStore _phraseStore;
  late final bool _ownsPhraseStore;
  late final BoximeSmsCodeStore _smsCodeStore;
  late final bool _ownsSmsCodeStore;
  late final BoximeBridge _bridge;
  late final bool _ownsBridge;

  bool _platformDark = false;
  bool _imeEnabled = !Platform.isAndroid;
  bool _imeSelected = !Platform.isAndroid;
  bool _smsPermissionGranted = false;
  int _dynamicSeedArgb = dynamicSeed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _platformDark = WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    _ownsStore = widget.settingsStore == null;
    _store = widget.settingsStore ?? BoximeSettingsStore();
    _ownsClipboardStore = widget.clipboardStore == null;
    _clipboardStore = widget.clipboardStore ?? BoximeClipboardStore();
    _ownsPhraseStore = widget.phraseStore == null;
    _phraseStore = widget.phraseStore ?? BoximePhraseStore();
    _ownsSmsCodeStore = widget.smsCodeStore == null;
    _smsCodeStore = widget.smsCodeStore ?? BoximeSmsCodeStore();
    _ownsBridge = widget.bridge == null;
    _bridge = widget.bridge ?? MockBoximeBridge();

    unawaited(_store.initialize());
    unawaited(_clipboardStore.initialize());
    unawaited(_phraseStore.initialize());
    unawaited(_smsCodeStore.initialize());
    unawaited(_refreshImeStatus());
  }

  Future<void> _refreshImeStatus() async {
    if (!Platform.isAndroid) return;
    try {
      final map = await _setupChannel.invokeMapMethod<String, Object?>('getImeStatus');
      if (!mounted || map == null) return;
      setState(() {
        _imeEnabled = map['enabled'] as bool? ?? false;
        _imeSelected = map['selected'] as bool? ?? false;
        _smsPermissionGranted = map['smsPermissionGranted'] as bool? ?? false;
        _dynamicSeedArgb = (map['dynamicSeedArgb'] as num?)?.toInt() ?? dynamicSeed;
      });
    } on MissingPluginException {
      // Ignore in tests.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshImeStatus());
      unawaited(_clipboardStore.refresh());
      unawaited(_phraseStore.refresh());
    }
  }

  @override
  void didChangePlatformBrightness() {
    final next = WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
    if (next != _platformDark && mounted) {
      setState(() => _platformDark = next);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsBridge) _bridge.dispose();
    if (_ownsStore) _store.dispose();
    if (_ownsClipboardStore) _clipboardStore.dispose();
    if (_ownsPhraseStore) _phraseStore.dispose();
    if (_ownsSmsCodeStore) _smsCodeStore.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_store, _clipboardStore, _phraseStore, _smsCodeStore]),
      builder: (_, _) {
        final s = _store.settings;
        final isDark = s.resolveDark(_platformDark);
        final palette = BuiltinThemePresets.resolve(
          themeId: s.selectedThemeId,
          dark: isDark,
          seedArgb: _dynamicSeedArgb,
          customThemes: s.customThemes,
          nativePalette: (st, d, {int seed = dynamicSeed}) => _bridge.palette(st, d, seed: seed),
        );
        final colorScheme = ColorScheme.fromSeed(
          seedColor: palette.accent,
          brightness: isDark ? Brightness.dark : Brightness.light,
        );
        return MaterialApp(
          title: '纸箱输入法',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: colorScheme,
            cardTheme: const CardThemeData(elevation: 0, margin: EdgeInsets.zero),
          ),
          home: _SettingsHomeScreen(
            store: _store,
            clipboardStore: _clipboardStore,
            phraseStore: _phraseStore,
            smsCodeStore: _smsCodeStore,
            bridge: _bridge,
            dynamicSeedArgb: _dynamicSeedArgb,
            imeEnabled: _imeEnabled,
            imeSelected: _imeSelected,
            smsPermissionGranted: _smsPermissionGranted,
            onRefreshImeStatus: _refreshImeStatus,
          ),
        );
      },
    );
  }
}

class _SettingsHomeScreen extends StatelessWidget {
  final BoximeSettingsStore store;
  final BoximeClipboardStore clipboardStore;
  final BoximePhraseStore phraseStore;
  final BoximeSmsCodeStore smsCodeStore;
  final BoximeBridge bridge;
  final int dynamicSeedArgb;
  final bool imeEnabled;
  final bool imeSelected;
  final bool smsPermissionGranted;
  final Future<void> Function() onRefreshImeStatus;

  const _SettingsHomeScreen({
    required this.store,
    required this.clipboardStore,
    required this.phraseStore,
    required this.smsCodeStore,
    required this.bridge,
    required this.dynamicSeedArgb,
    required this.imeEnabled,
    required this.imeSelected,
    required this.smsPermissionGranted,
    required this.onRefreshImeStatus,
  });

  String _themeSummary(BoximeSettings s) {
    final name = BuiltinThemePresets.labelFor(s.selectedThemeId, s.customThemes);
    final customSuffix = s.customThemes.isEmpty ? '' : ' · ${s.customThemes.length} 套自定义';
    return '$name · ${s.darkMode.label}$customSuffix';
  }

  String _layoutSummary(BoximeSettings s) {
    final slot = s.chineseSlot == KeyboardKind.t9 ? '九键' : '26 键';
    final pH = s.geometry.portrait.heightDp.round();
    final lMode = s.geometry.landscape.floatingAutoLandscape ? '横屏悬浮' : '横屏停靠';
    return '$slot · 竖屏 ${pH}dp · $lMode';
  }

  String _toolbarSummary(BoximeSettings s) {
    return '${s.toolbar.pinnedTools.length} 项置顶 · 左:${s.navBar.leftAction.label} / 右:${s.navBar.rightAction.label}';
  }

  String _feedbackSummary(BoximeSettings s) {
    final vib = s.feedback.vibrationMode == VibrationMode.custom
        ? '振动 ${s.feedback.vibrationLevel} 档'
        : s.feedback.vibrationMode.label;
    final sound = s.feedback.soundEnabled ? '按键音开' : '静音';
    return '$vib · $sound · ${s.gesture.symbolGestureMode.label}';
  }

  String _engineSummary(BoximeSettings s) {
    final b = s.inputBehavior;
    final abbrev = b.enableAbbreviation ? '简拼开' : '简拼关';
    return '${b.previewMode.label} · 候选 ${b.candidateFontSizeSp.round()}sp · $abbrev';
  }

  String _clipboardSummary(BoximeSettings s) {
    final clip = s.clipboard.enabled ? '${clipboardStore.items.length} 条剪贴' : '剪贴板已关';
    return '$clip · ${phraseStore.items.length} 条常用语';
  }

  Future<void> _confirmReset(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复全部默认设置？'),
        content: const Text('将重置外观、尺寸、键位映射、振动手势、工具栏与底栏设置，并立即同步到系统键盘。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认重置')),
        ],
      ),
    );
    if (confirmed == true) {
      await store.resetAll();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('全部设置已恢复默认并同步')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = store.settings;
    final cs = Theme.of(context).colorScheme;
    final ready = imeEnabled && imeSelected;

    void push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

    return Scaffold(
      appBar: AppBar(
        title: const Text('纸箱输入法', style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          TextButton.icon(
            onPressed: () => push(
              InputPlaygroundPage(
                settingsStore: store,
                clipboardStore: clipboardStore,
                phraseStore: phraseStore,
                smsCodeStore: smsCodeStore,
                bridge: bridge,
              ),
            ),
            icon: const Icon(Icons.keyboard_alt_outlined, size: 19),
            label: const Text('输入测试'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          _ImeStatusBanner(
            enabled: imeEnabled,
            selected: imeSelected,
            ready: ready,
            onOpenSettings: () async {
              await _setupChannel.invokeMethod<void>('openImeSettings');
              await onRefreshImeStatus();
            },
            onShowPicker: () async {
              await _setupChannel.invokeMethod<void>('showImePicker');
              await Future<void>.delayed(const Duration(milliseconds: 500));
              await onRefreshImeStatus();
            },
            onOpenPlayground: () => push(
              InputPlaygroundPage(
                settingsStore: store,
                clipboardStore: clipboardStore,
                phraseStore: phraseStore,
                smsCodeStore: smsCodeStore,
                bridge: bridge,
              ),
            ),
          ),
          const SizedBox(height: 18),
          _GroupHeader('键盘外观与定制'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_appearance'),
                  leading: const Icon(Icons.palette_outlined),
                  title: const Text('外观与 GUI 主题编辑器'),
                  subtitle: Text(_themeSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    AppearanceSettingsPage(
                      store: store,
                      bridge: bridge,
                      dynamicSeedArgb: dynamicSeedArgb,
                    ),
                  ),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_layout'),
                  leading: const Icon(Icons.aspect_ratio_rounded),
                  title: const Text('键盘布局、尺寸与悬浮'),
                  subtitle: Text(_layoutSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(LayoutSizeSettingsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_key_mapping'),
                  leading: const Icon(Icons.keyboard_command_key_rounded),
                  title: const Text('键位映射与侧栏符号'),
                  subtitle: const Text('26 键上滑符号 · 九键字母组 · 九键/数字侧栏符号'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(KeyMappingSettingsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_toolbar'),
                  leading: const Icon(Icons.tune_rounded),
                  title: const Text('工具栏与全面屏快捷栏'),
                  subtitle: Text(_toolbarSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(ToolbarNavSettingsPage(store: store)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _GroupHeader('手感与输入引擎'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_feedback'),
                  leading: const Icon(Icons.vibration_rounded),
                  title: const Text('振动反馈、音效与手势'),
                  subtitle: Text(_feedbackSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(FeedbackGestureSettingsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_engine'),
                  leading: const Icon(Icons.translate_rounded),
                  title: const Text('上屏、候选显示与模糊音'),
                  subtitle: Text(_engineSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(InputEngineSettingsPage(store: store, bridge: bridge)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _GroupHeader('实用工具'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_clipboard'),
                  leading: const Icon(Icons.content_paste_rounded),
                  title: const Text('剪贴板历史与常用语'),
                  subtitle: Text(_clipboardSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    ClipboardSettingsPage(
                      settingsStore: store,
                      clipboardStore: clipboardStore,
                      phraseStore: phraseStore,
                    ),
                  ),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_sms_code'),
                  leading: const Icon(Icons.sms_outlined),
                  title: const Text('短信验证码快捷填入'),
                  subtitle: Text(s.smsCode.enabled ? '已开启 · 临时浮现不写入剪贴板' : '已关闭 · 按需授权使用'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    SmsCodeSettingsPage(
                      settingsStore: store,
                      smsCodeStore: smsCodeStore,
                      initialPermissionGranted: smsPermissionGranted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _GroupHeader('备份、测试与维护'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_backup'),
                  leading: const Icon(Icons.import_export_rounded),
                  title: const Text('设置分享备份、日志与关于'),
                  subtitle: const Text('一键导出/导入全部设置与自定义主题 · 诊断日志'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(BackupDiagnosticsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_playground'),
                  leading: const Icon(Icons.edit_note_rounded),
                  title: const Text('输入测试台'),
                  subtitle: const Text('唤起系统纸箱键盘直接体验打字、调大小、悬浮与剪贴板'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    InputPlaygroundPage(
                settingsStore: store,
                clipboardStore: clipboardStore,
                phraseStore: phraseStore,
                smsCodeStore: smsCodeStore,
                bridge: bridge,
              ),
                  ),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_reset'),
                  leading: Icon(Icons.restart_alt_rounded, color: cs.error),
                  title: Text('恢复全部默认设置', style: TextStyle(color: cs.error)),
                  subtitle: const Text('所有设置修改均自动实时同步至系统输入法'),
                  onTap: () => _confirmReset(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ImeStatusBanner extends StatelessWidget {
  final bool enabled;
  final bool selected;
  final bool ready;
  final VoidCallback onOpenSettings;
  final VoidCallback onShowPicker;
  final VoidCallback onOpenPlayground;

  const _ImeStatusBanner({
    required this.enabled,
    required this.selected,
    required this.ready,
    required this.onOpenSettings,
    required this.onShowPicker,
    required this.onOpenPlayground,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (ready) {
      return Card(
        color: cs.primaryContainer,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(Icons.check_circle_rounded, color: cs.onPrimaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '纸箱输入法已就绪',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: cs.onPrimaryContainer,
                      ),
                    ),
                    Text(
                      '所有修改实时热同步到系统键盘',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: cs.onPrimaryContainer.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
              FilledButton.tonal(
                onPressed: onOpenPlayground,
                child: const Text('测试打字'),
              ),
            ],
          ),
        ),
      );
    }

    return Card(
      color: cs.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '启用纸箱输入法',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: cs.onSecondaryContainer,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              !enabled ? '第 1 步：在系统设置中勾选纸箱输入法' : '第 2 步：将纸箱输入法切换为当前默认输入法',
              style: TextStyle(fontSize: 13, color: cs.onSecondaryContainer),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: onOpenSettings,
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: Text(enabled ? '已启用' : '去启用'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onShowPicker,
                    icon: const Icon(Icons.keyboard_alt_outlined, size: 18),
                    label: const Text('切换默认'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  final String title;
  const _GroupHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
