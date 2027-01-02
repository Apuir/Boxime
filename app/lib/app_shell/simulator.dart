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
import 'pages/privacy_page.dart';
import 'pages/personal_words_page.dart';
import 'pages/models_page.dart';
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
    _platformDark =
        WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark;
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
    // 仅绘制布局预览。学习数据和词典操作必须由输入法实例确认。
    _bridge = widget.bridge ?? LiteralBoximeBridge();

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
            palette: palette,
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
  final ThemePalette palette;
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
    required this.palette,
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
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已恢复默认设置')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = store.settings;

    void push(Widget page) {
      FocusManager.instance.primaryFocus?.unfocus();
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }

    final banner = _ImeStatusBanner(
      enabled: imeEnabled,
      selected: imeSelected,
      ready: imeEnabled && imeSelected,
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
    );

    return _SettingsMenu(
      banner: banner,
      groups: {
        '键盘': [
          _SettingsEntry(
            'layout',
            '布局与尺寸',
            Icons.aspect_ratio_rounded,
            () => push(LayoutSizeSettingsPage(store: store)),
            summary: _layoutSummary(s),
            keywords: '九键 9键 T9 26键 全键 全拼 拼音 手写 高度 宽度 单手 横屏 悬浮',
          ),
          _SettingsEntry(
            'appearance',
            '外观与主题',
            Icons.palette_outlined,
            () => push(
              AppearanceSettingsPage(
                store: store,
                bridge: bridge,
                dynamicSeedArgb: dynamicSeedArgb,
              ),
            ),
            summary: _themeSummary(s),
            keywords: '皮肤 深色 浅色 动态 颜色 自定义 暗色 夜间',
          ),
          _SettingsEntry(
            'key_mapping',
            '键位映射',
            Icons.keyboard_command_key_rounded,
            () => push(KeyMappingSettingsPage(store: store)),
            keywords: '上滑 按键 符号 九键 侧栏 字母',
          ),
          _SettingsEntry(
            'toolbar',
            '工具栏与底栏',
            Icons.tune_rounded,
            () => push(ToolbarNavSettingsPage(store: store)),
            summary: _toolbarSummary(s),
            keywords: '快捷栏 导航 固定 自定义 撤销 重做 工具箱',
          ),
        ],
        '输入偏好': [
          _SettingsEntry('words', '个人词库', Icons.menu_book_outlined, () => push(const PersonalWordsPage()), keywords: '自造词 简拼 固定 忘记 导出 个人学习'),
          _SettingsEntry('models', '离线模型', Icons.memory_outlined, () => push(const ModelsPage()), keywords: '离线智能 NPU CPU ONNX 语言模型 导入 回退 卸载'),
          _SettingsEntry(
            'engine',
            '输入与引擎',
            Icons.translate_rounded,
            () => push(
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
            summary: _engineSummary(s),
            keywords: '候选 字号 预测 预编辑 纠错 简拼 词频 重置 联想 模糊音 表情 标点 模型 拼音 双拼 小鹤 自然码 微软 搜狗',
          ),
          _SettingsEntry(
            'feedback',
            '反馈与手势',
            Icons.vibration_rounded,
            () => push(FeedbackGestureSettingsPage(store: store)),
            summary: _feedbackSummary(s),
            keywords: '音效 声音 振动 震动 长按 空格 双击 句号 光标 气泡 上滑',
          ),
          _SettingsEntry(
            'privacy',
            '隐私与无痕输入',
            Icons.shield_outlined,
            () => push(PrivacyPage(store: store)),
            summary: s.incognito
                ? '无痕已开启'
                : s.incognitoPackages.isEmpty
                ? '按输入框自动保护'
                : '${s.incognitoPackages.length} 个应用启用无痕',
            keywords: '密码 学习 包名 指定应用 个人数据',
          ),
        ],
        '语音与手写': [
          _SettingsEntry(
            'handwriting',
            '手写输入',
            Icons.draw_outlined,
            () => push(HandwritingSettingsPage(store: store, service: handwritingService)),
            summary: handwritingService.status.ready ? '已就绪' : '未就绪',
            keywords: '模型 笔画 笔迹 全屏 生僻字',
          ),
          _SettingsEntry(
            'voice',
            '离线语音',
            Icons.mic_none_rounded,
            () => push(VoiceSettingsPage(store: store, service: voiceService)),
            summary: voiceService.status.modelReady ? '已就绪' : '未安装',
            keywords: '模型 说话 录音 麦克风',
          ),
        ],
        '实用工具': [
          _SettingsEntry(
            'clipboard',
            '剪贴板与常用语',
            Icons.content_paste_rounded,
            () => push(
              ClipboardSettingsPage(
                palette: palette,
                settingsStore: store,
                clipboardStore: clipboardStore,
                phraseStore: phraseStore,
              ),
            ),
            summary: _clipboardSummary(s),
            keywords: '剪切板 快捷粘贴 历史 收藏 复制 短语',
          ),
          _SettingsEntry(
            'sms_code',
            '短信验证码',
            Icons.sms_outlined,
            () => push(
              SmsCodeSettingsPage(
                settingsStore: store,
                smsCodeStore: smsCodeStore,
                initialPermissionGranted: smsPermissionGranted,
              ),
            ),
            summary: s.smsCode.enabled ? '已开启' : '已关闭',
            keywords: '填入 OTP 权限',
          ),
        ],
        '高级设置': [
          _SettingsEntry(
            'schemes',
            'Rime 方案管理',
            Icons.folder_special_outlined,
            () => push(SchemeManagerPage(schemeStore: schemeStore)),
            summary: schemeStore.status.activeSchemeName,
            keywords: '词典 词库 文件 导入 编译 部署',
          ),
          _SettingsEntry(
            'backup',
            '备份与日志',
            Icons.import_export_rounded,
            () => push(BackupDiagnosticsPage(store: store)),
            keywords: '恢复 备份 迁移 导入 导出 诊断 隐私 关于 版本',
          ),
          _SettingsEntry(
            'reset',
            '恢复默认设置',
            Icons.restart_alt_rounded,
            () => _confirmReset(context),
            keywords: '重置 全部 还原',
          ),
        ],
      },
    );
  }
}

class _SettingsEntry {
  final String id;
  final String title;
  final IconData icon;
  final VoidCallback onTap;
  final String? summary;
  final String keywords;

  const _SettingsEntry(
    this.id,
    this.title,
    this.icon,
    this.onTap, {
    this.summary,
    required this.keywords,
  });

  bool matches(String group, List<String> terms) {
    final haystack = '$group $title $keywords ${summary ?? ''}'.toLowerCase();
    return terms.every(haystack.contains);
  }

  Widget tile(BuildContext context) {
    final reset = id == 'reset';
    final color = reset ? Theme.of(context).colorScheme.error : null;
    return ListTile(
      key: Key('settings_tile_$id'),
      leading: Icon(icon, color: color),
      title: Text(
        title,
        style: TextStyle(color: color, fontWeight: FontWeight.w500),
      ),
      subtitle: summary != null
          ? Text(summary!, maxLines: 2, overflow: TextOverflow.ellipsis)
          : null,
      trailing: reset ? null : const Icon(Icons.chevron_right_rounded, size: 21),
      onTap: onTap,
    );
  }
}

class _SettingsMenu extends StatefulWidget {
  final Widget banner;
  final Map<String, List<_SettingsEntry>> groups;
  const _SettingsMenu({required this.banner, required this.groups});

  @override
  State<_SettingsMenu> createState() => _SettingsMenuState();
}

class _SettingsMenuState extends State<_SettingsMenu> {
  String? _query;

  @override
  Widget build(BuildContext context) {
    final searching = _query != null;
    final terms = searching ? _query!.trim().toLowerCase().split(RegExp(r'\s+')) : const <String>[];
    final children = <Widget>[];
    if (!searching) children.add(widget.banner);
    for (final group in widget.groups.entries) {
      final rows = [
        for (final item in group.value)
          if (!searching || item.matches(group.key, terms)) item.tile(context),
      ];
      if (rows.isEmpty) continue;
      children.add(
        Padding(padding: const EdgeInsets.only(top: 16), child: _GroupHeader(group.key)),
      );
      children.add(
        Card(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 56),
                rows[i],
              ],
            ],
          ),
        ),
      );
    }
    if (children.isEmpty) {
      children.add(
        const Padding(
          padding: EdgeInsets.only(top: 64),
          child: Center(child: Text('没有找到相关设置，请换个关键词')),
        ),
      );
    }

    void closeSearch() => setState(() => _query = null);
    return PopScope(
      canPop: !searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && searching) closeSearch();
      },
      child: Scaffold(
        appBar: AppBar(
          title: searching
              ? TextField(
                  key: const Key('settings_search_field'),
                  autofocus: true,
                  decoration: const InputDecoration(hintText: '搜索设置', border: InputBorder.none),
                  enableIMEPersonalizedLearning: false,
                  onChanged: (value) => setState(() => _query = value),
                )
              : const Text('纸箱输入法', style: TextStyle(fontWeight: FontWeight.w700)),
          actions: [
            IconButton(
              tooltip: searching ? '退出搜索' : '搜索设置',
              onPressed: searching ? closeSearch : () => setState(() => _query = ''),
              icon: Icon(searching ? Icons.close_rounded : Icons.search_rounded),
            ),
          ],
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              key: PageStorageKey(searching ? 'settings_results' : 'settings_menu'),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
              children: children,
            ),
          ),
        ),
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
                  style: TextStyle(fontWeight: FontWeight.w700, color: cs.onPrimaryContainer),
                ),
              ),
              Flexible(
                child: FilledButton.tonal(
                  key: const Key('settings_tile_playground'),
                  onPressed: onOpenPlayground,
                  child: const Text('输入测试'),
                ),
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
              !enabled ? '在系统设置中启用纸箱输入法，然后将它设为默认。' : '切换为默认输入法，即可试用下方的键盘设置。',
              style: TextStyle(fontSize: 13, color: cs.onSecondaryContainer),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: enabled ? onShowPicker : onOpenSettings,
              icon: Icon(enabled ? Icons.keyboard_alt_outlined : Icons.settings_outlined, size: 18),
              label: Text(enabled ? '选择默认输入法' : '去启用'),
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
