import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ffi/boxime_ffi.dart';
import '../models/custom_theme.dart';
import '../models/layout.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/handwriting_service.dart';
import '../settings/phrase_store.dart';
import '../settings/scheme_store.dart';
import '../settings/settings_store.dart';
import '../settings/sms_code_store.dart';
import '../settings/voice_service.dart';
import 'pages/appearance_page.dart';
import 'pages/backup_diagnostics_page.dart';
import 'pages/clipboard_page.dart';
import 'pages/feedback_gesture_page.dart';
import 'pages/handwriting_page.dart';
import 'pages/input_engine_page.dart';
import 'pages/key_mapping_page.dart';
import 'pages/layout_size_page.dart';
import 'pages/playground_page.dart';
import 'pages/scheme_manager_page.dart';
import 'pages/sms_code_page.dart';
import 'pages/toolbar_nav_page.dart';
import 'pages/voice_page.dart';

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
  late final BoximeHandwritingService _handwritingService;
  late final BoximeVoiceService _voiceService;
  late final BoximeSchemeStore _schemeStore;
  late final BoximeBridge _bridge;
  late final bool _ownsBridge;

  bool _platformDark = false;
  bool _imeEnabled = !Platform.isAndroid;
  bool _imeSelected = !Platform.isAndroid;
  bool _smsPermissionGranted = false;
  bool _nwpInstalled = false;
  String _nwpDir = '';
  int _nwpBytes = 0;
  bool _lmInstalled = false;
  int _lmBytes = 0;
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
    _handwritingService = BoximeHandwritingService(bindPlatform: Platform.isAndroid);
    _voiceService = BoximeVoiceService(bindPlatform: Platform.isAndroid);
    _schemeStore = BoximeSchemeStore(bindPlatform: Platform.isAndroid);
    _ownsBridge = widget.bridge == null;
    _bridge = widget.bridge ?? MockBoximeBridge();

    unawaited(_store.initialize());
    unawaited(_clipboardStore.initialize());
    unawaited(_phraseStore.initialize());
    unawaited(_smsCodeStore.initialize());
    unawaited(_handwritingService.refreshStatus());
    unawaited(_voiceService.refreshStatus());
    unawaited(_schemeStore.ensureDeployedIfNeeded());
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
        _nwpInstalled = map['nwpInstalled'] as bool? ?? false;
        _nwpDir = map['nwpDir']?.toString() ?? '';
        _nwpBytes = (map['nwpBytes'] as num?)?.toInt() ?? 0;
        _lmInstalled = map['lmInstalled'] as bool? ?? false;
        _lmBytes = (map['lmBytes'] as num?)?.toInt() ?? 0;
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
      unawaited(_handwritingService.refreshStatus());
      unawaited(_voiceService.refreshStatus());
      unawaited(_schemeStore.refresh());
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
    _handwritingService.dispose();
    _voiceService.dispose();
    _schemeStore.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _store,
        _clipboardStore,
        _phraseStore,
        _smsCodeStore,
        _handwritingService,
        _voiceService,
        _schemeStore,
      ]),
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
            handwritingService: _handwritingService,
            voiceService: _voiceService,
            schemeStore: _schemeStore,
            bridge: _bridge,
            dynamicSeedArgb: _dynamicSeedArgb,
            imeEnabled: _imeEnabled,
            imeSelected: _imeSelected,
            smsPermissionGranted: _smsPermissionGranted,
            nwpInstalled: _nwpInstalled,
            nwpDir: _nwpDir,
            nwpBytes: _nwpBytes,
            lmInstalled: _lmInstalled,
            lmBytes: _lmBytes,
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
  final BoximeHandwritingService handwritingService;
  final BoximeVoiceService voiceService;
  final BoximeSchemeStore schemeStore;
  final BoximeBridge bridge;
  final int dynamicSeedArgb;
  final bool imeEnabled;
  final bool imeSelected;
  final bool smsPermissionGranted;
  final bool nwpInstalled;
  final String nwpDir;
  final int nwpBytes;
  final bool lmInstalled;
  final int lmBytes;
  final Future<void> Function() onRefreshImeStatus;

  const _SettingsHomeScreen({
    required this.store,
    required this.clipboardStore,
    required this.phraseStore,
    required this.smsCodeStore,
    required this.handwritingService,
    required this.voiceService,
    required this.schemeStore,
    required this.bridge,
    required this.dynamicSeedArgb,
    required this.imeEnabled,
    required this.imeSelected,
    required this.smsPermissionGranted,
    required this.nwpInstalled,
    required this.nwpDir,
    required this.nwpBytes,
    required this.lmInstalled,
    required this.lmBytes,
    required this.onRefreshImeStatus,
  });

  String _themeSummary(BoximeSettings s) {
    final name = BuiltinThemePresets.labelFor(s.selectedThemeId, s.customThemes);
    return '$name / ${s.darkMode.label}';
  }

  String _layoutSummary(BoximeSettings s) {
    final slot = switch (s.chineseSlot) {
      KeyboardKind.qwerty => '26 键',
      KeyboardKind.handwriting => '手写',
      _ => '九键',
    };
    return '$slot / ${s.geometry.portrait.heightDp.round()} dp';
  }

  String _toolbarSummary(BoximeSettings s) {
    return '${s.toolbar.pinnedTools.length} 项固定';
  }

  String _feedbackSummary(BoximeSettings s) {
    final vib = s.feedback.vibrationMode == VibrationMode.custom
        ? '振动 ${s.feedback.vibrationLevel} 档'
        : s.feedback.vibrationMode.label;
    final sound = s.feedback.soundEnabled ? '音效开' : '静音';
    return '$vib / $sound';
  }

  String _engineSummary(BoximeSettings s) {
    return s.inputBehavior.previewMode.label;
  }

  String _clipboardSummary(BoximeSettings s) {
    return '${clipboardStore.items.length} 条记录 / ${phraseStore.items.length} 条常用语';
  }

  Future<void> _confirmReset(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复默认设置？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('重置')),
        ],
      ),
    );
    if (confirmed == true) {
      await store.resetAll();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已恢复默认设置')),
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
          _GroupHeader('键盘'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_appearance'),
                  leading: const Icon(Icons.palette_outlined),
                  title: const Text('外观与主题'),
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
                  title: const Text('布局与尺寸'),
                  subtitle: Text(_layoutSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(LayoutSizeSettingsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_key_mapping'),
                  leading: const Icon(Icons.keyboard_command_key_rounded),
                  title: const Text('键位映射'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(KeyMappingSettingsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_toolbar'),
                  leading: const Icon(Icons.tune_rounded),
                  title: const Text('工具栏与底栏'),
                  subtitle: Text(_toolbarSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(ToolbarNavSettingsPage(store: store)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _GroupHeader('输入'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_feedback'),
                  leading: const Icon(Icons.vibration_rounded),
                  title: const Text('反馈与手势'),
                  subtitle: Text(_feedbackSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(FeedbackGestureSettingsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_schemes'),
                  leading: const Icon(Icons.folder_special_outlined),
                  title: const Text('Rime 方案管理'),
                  subtitle: Text(schemeStore.status.activeSchemeName),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(SchemeManagerPage(schemeStore: schemeStore)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_engine'),
                  leading: const Icon(Icons.translate_rounded),
                  title: const Text('输入与引擎'),
                  subtitle: Text(_engineSummary(s)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    InputEngineSettingsPage(
                      store: store,
                      bridge: bridge,
                      schemeStore: schemeStore,
                      nwpInstalled: nwpInstalled,
                      nwpDir: nwpDir,
                      nwpBytes: nwpBytes,
                      lmInstalled: lmInstalled,
                      lmBytes: lmBytes,
                      onRefreshStatus: onRefreshImeStatus,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          _GroupHeader('手写与语音'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_handwriting'),
                  leading: const Icon(Icons.draw_outlined),
                  title: const Text('手写输入'),
                  subtitle: Text(handwritingService.status.ready ? '已就绪' : '未下载'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    HandwritingSettingsPage(
                      store: store,
                      service: handwritingService,
                    ),
                  ),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_voice'),
                  leading: const Icon(Icons.mic_none_rounded),
                  title: const Text('离线语音'),
                  subtitle: Text(voiceService.status.modelReady ? '已就绪' : '未安装'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(
                    VoiceSettingsPage(
                      store: store,
                      service: voiceService,
                    ),
                  ),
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
                  title: const Text('剪贴板与常用语'),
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
                  title: const Text('短信验证码'),
                  subtitle: Text(s.smsCode.enabled ? '已开启' : '已关闭'),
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
          _GroupHeader('其他'),
          Card(
            color: cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  key: const Key('settings_tile_backup'),
                  leading: const Icon(Icons.import_export_rounded),
                  title: const Text('备份与日志'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(BackupDiagnosticsPage(store: store)),
                ),
                const Divider(height: 1, indent: 56),
                ListTile(
                  key: const Key('settings_tile_playground'),
                  leading: const Icon(Icons.edit_note_rounded),
                  title: const Text('输入测试'),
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
                  title: Text('恢复默认设置', style: TextStyle(color: cs.error)),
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
                child: Text(
                  '纸箱输入法已启用',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: cs.onPrimaryContainer,
                  ),
                ),
              ),
              FilledButton.tonal(
                onPressed: onOpenPlayground,
                child: const Text('测试'),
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
