import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';

import 'custom_theme.dart';
import 'engine.dart';
import 'layout.dart';

enum BoximeThemeMode {
  system('system', '跟随系统'),
  light('light', '浅色'),
  dark('dark', '深色');

  const BoximeThemeMode(this.wire, this.label);
  final String wire;
  final String label;

  static BoximeThemeMode fromWire(Object? value) {
    if (value is String) {
      for (final mode in values) {
        if (mode.wire == value) return mode;
      }
    }
    return BoximeThemeMode.system;
  }
}

enum KeyboardHorizontalAlign {
  left('left', '靠左'),
  center('center', '居中'),
  right('right', '靠右');

  const KeyboardHorizontalAlign(this.wire, this.label);
  final String wire;
  final String label;

  static KeyboardHorizontalAlign fromWire(Object? value) {
    if (value is String) {
      for (final align in values) {
        if (align.wire == value) return align;
      }
    }
    return KeyboardHorizontalAlign.center;
  }
}

enum BoximeToolId {
  convert('convert', '本地转换', '转换', true),
  incognito('incognito', '无痕输入', '无痕', true),
  undo('undo', '撤销', '撤销', true),
  redo('redo', '重做', '重做', true),
  layoutSwitch('layout_switch', '切换布局', '布局', true),
  clipboard('clipboard', '剪贴板', '剪贴板', true),
  phrases('phrases', '常用语', '常用语', true),
  textEdit('text_edit', '文本编辑', '编辑', true),
  emoji('emoji', '表情面板', '表情', true),
  emojiCandidates('emoji_candidates', '表情输入', '表情输入', true),
  prediction('prediction', '候选预测', '预测', true),
  candidateComment('candidate_comment', '候选注释', '注释', true),
  halfWidthPunct('half_width_punct', '半角标点', '半角', true),
  abbreviation('abbreviation', '首字母简拼', '简拼', true),
  resize('resize', '调整大小', '调大小', true),
  floating('floating', '悬浮键盘', '悬浮', true),
  oneHanded('one_handed', '单手模式', '单手', true),
  symbol('symbol', '符号', '符号', true),
  number('number', '数字键盘', '数字', true),
  theme('theme', '主题', '主题', true),
  voice('voice', '离线语音', '语音', true),
  handwriting('handwriting', '手写找字', '手写', true),
  reloadEngine('reload_engine', '重启引擎', '重载', true),
  settings('settings', '设置', '设置', true),
  dismiss('dismiss', '收起键盘', '收起', true);

  const BoximeToolId(this.wire, this.label, this.shortLabel, this.implemented);
  final String wire;
  final String shortLabel;
  final String label;
  final bool implemented;

  static BoximeToolId? tryFromWire(Object? value) {
    if (value is String) {
      for (final id in values) {
        if (id.wire == value) return id;
      }
    }
    return null;
  }
}

@immutable
class ToolbarSettings {
  static const int minPinnedCount = 1;
  static const int maxPinnedCount = 8;

  static const List<BoximeToolId> defaultPinned = [
    BoximeToolId.voice,
    BoximeToolId.clipboard,
    BoximeToolId.emoji,
    BoximeToolId.textEdit,
    BoximeToolId.layoutSwitch,
  ];

  final List<BoximeToolId> pinnedTools;
  final bool showDismissButton;

  const ToolbarSettings({
    this.pinnedTools = defaultPinned,
    this.showDismissButton = true,
  });

  static List<BoximeToolId> sanitizePinned(Iterable<BoximeToolId> raw) {
    final seen = <BoximeToolId>{};
    final result = <BoximeToolId>[];
    for (final item in raw) {
      if (item == BoximeToolId.dismiss) continue;
      if (seen.add(item)) {
        result.add(item);
        if (result.length >= maxPinnedCount) break;
      }
    }
    return result.isEmpty
        ? List<BoximeToolId>.unmodifiable(defaultPinned)
        : List.unmodifiable(result);
  }

  factory ToolbarSettings.fromJson(Json? j) {
    if (j == null) return const ToolbarSettings();
    final rawList = j['pinned_tools'];
    final parsed = <BoximeToolId>[];
    if (rawList is List) {
      for (final entry in rawList) {
        final id = BoximeToolId.tryFromWire(entry);
        if (id != null) parsed.add(id);
      }
    }
    return ToolbarSettings(
      pinnedTools: parsed.isEmpty ? defaultPinned : sanitizePinned(parsed),
      showDismissButton: j['show_dismiss_button'] as bool? ?? true,
    );
  }

  Json toJson() => {
        'pinned_tools': [for (final t in pinnedTools) t.wire],
        'show_dismiss_button': showDismissButton,
      };

  ToolbarSettings copyWith({
    List<BoximeToolId>? pinnedTools,
    bool? showDismissButton,
  }) {
    return ToolbarSettings(
      pinnedTools: pinnedTools == null ? this.pinnedTools : sanitizePinned(pinnedTools),
      showDismissButton: showDismissButton ?? this.showDismissButton,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ToolbarSettings &&
          listEquals(pinnedTools, other.pinnedTools) &&
          showDismissButton == other.showDismissButton;

  @override
  int get hashCode => Object.hash(Object.hashAll(pinnedTools), showDismissButton);
}

enum NavBarAction {
  switchIme('switch_ime', '切换输入法'),
  clipboard('clipboard', '剪贴板'),
  phrases('phrases', '常用语'),
  textEdit('text_edit', '文本编辑'),
  symbol('symbol', '符号面板'),
  number('number', '数字键盘'),
  toolDrawer('tool_drawer', '更多工具'),
  resize('resize', '调整大小'),
  dismiss('dismiss', '收起键盘'),
  none('none', '留空');

  const NavBarAction(this.wire, this.label);
  final String wire;
  final String label;

  static NavBarAction fromWire(Object? raw, {required NavBarAction fallback}) {
    if (raw is String) {
      for (final action in values) {
        if (action.wire == raw) return action;
      }
    }
    return fallback;
  }
}

@immutable
class NavBarSettings {
  final bool enabled;
  final NavBarAction leftAction;
  final NavBarAction rightAction;
  /// `0` follows system navigation bar height; otherwise explicit dp (0..96).
  final double heightDp;
  final double minHeightDp;
  final double bottomGapDp;
  final double sideMarginDp;
  final double bottomOffsetDp;

  const NavBarSettings({
    this.enabled = true,
    this.leftAction = NavBarAction.switchIme,
    this.rightAction = NavBarAction.phrases,
    this.heightDp = 0.0,
    this.minHeightDp = 40.0,
    this.bottomGapDp = 0.0,
    this.sideMarginDp = 0.0,
    this.bottomOffsetDp = 0.0,
  });

  factory NavBarSettings.fromJson(Json? j) {
    if (j == null) return const NavBarSettings();
    double d(String k, double def, double max) {
      final v = j[k];
      return v is num && v.isFinite ? v.toDouble().clamp(0.0, max).toDouble() : def;
    }

    return NavBarSettings(
      enabled: j['enabled'] as bool? ?? true,
      leftAction: NavBarAction.fromWire(j['left_action'], fallback: NavBarAction.switchIme),
      rightAction: NavBarAction.fromWire(j['right_action'], fallback: NavBarAction.phrases),
      heightDp: d('height_dp', 0.0, 96.0),
      minHeightDp: d('min_height_dp', 40.0, 96.0),
      bottomGapDp: d('bottom_gap_dp', 0.0, 48.0),
      sideMarginDp: d('side_margin_dp', 0.0, 96.0),
      bottomOffsetDp: d('bottom_offset_dp', 0.0, 48.0),
    );
  }

  Json toJson() => {
        'enabled': enabled,
        'left_action': leftAction.wire,
        'right_action': rightAction.wire,
        'height_dp': heightDp,
        'min_height_dp': minHeightDp,
        'bottom_gap_dp': bottomGapDp,
        'side_margin_dp': sideMarginDp,
        'bottom_offset_dp': bottomOffsetDp,
      };

  NavBarSettings copyWith({
    bool? enabled,
    NavBarAction? leftAction,
    NavBarAction? rightAction,
    double? heightDp,
    double? minHeightDp,
    double? bottomGapDp,
    double? sideMarginDp,
    double? bottomOffsetDp,
  }) {
    return NavBarSettings(
      enabled: enabled ?? this.enabled,
      leftAction: leftAction ?? this.leftAction,
      rightAction: rightAction ?? this.rightAction,
      heightDp: (heightDp ?? this.heightDp).clamp(0.0, 96.0).toDouble(),
      minHeightDp: (minHeightDp ?? this.minHeightDp).clamp(0.0, 96.0).toDouble(),
      bottomGapDp: (bottomGapDp ?? this.bottomGapDp).clamp(0.0, 48.0).toDouble(),
      sideMarginDp: (sideMarginDp ?? this.sideMarginDp).clamp(0.0, 96.0).toDouble(),
      bottomOffsetDp: (bottomOffsetDp ?? this.bottomOffsetDp).clamp(0.0, 48.0).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NavBarSettings &&
          enabled == other.enabled &&
          leftAction == other.leftAction &&
          rightAction == other.rightAction &&
          heightDp == other.heightDp &&
          minHeightDp == other.minHeightDp &&
          bottomGapDp == other.bottomGapDp &&
          sideMarginDp == other.sideMarginDp &&
          bottomOffsetDp == other.bottomOffsetDp;

  @override
  int get hashCode => Object.hash(
        enabled,
        leftAction,
        rightAction,
        heightDp,
        minHeightDp,
        bottomGapDp,
        sideMarginDp,
        bottomOffsetDp,
      );
}

enum VibrationMode {
  system('system', '系统触感'),
  custom('custom', '自定义强度'),
  off('off', '关闭');

  const VibrationMode(this.wire, this.label);
  final String wire;
  final String label;

  static VibrationMode fromWire(Object? v) {
    if (v is String) {
      for (final mode in values) {
        if (mode.wire == v) return mode;
      }
    }
    return VibrationMode.system;
  }
}

enum SymbolGestureMode {
  both('both', '长按与上滑均可'),
  longPressOnly('long_press', '仅长按弹出气泡'),
  swipeUpOnly('swipe_up', '仅上滑快速输入');

  const SymbolGestureMode(this.wire, this.label);
  final String wire;
  final String label;

  static SymbolGestureMode fromWire(Object? v) {
    if (v is String) {
      for (final mode in values) {
        if (mode.wire == v) return mode;
      }
    }
    return SymbolGestureMode.both;
  }
}

@immutable
class FeedbackSettings {
  final VibrationMode vibrationMode;
  final int vibrationLevel;
  final bool vibrationIgnoreSystem;
  final bool soundEnabled;
  final double soundVolume;
  final bool showKeyPopup;
  final bool keyBorderStroke;
  final bool rippleEffect;
  final double keyGapHorizontalDp;
  final double keyGapVerticalDp;

  const FeedbackSettings({
    this.vibrationMode = VibrationMode.system,
    this.vibrationLevel = 6,
    this.vibrationIgnoreSystem = true,
    this.soundEnabled = false,
    this.soundVolume = 0.5,
    this.showKeyPopup = true,
    this.keyBorderStroke = false,
    this.rippleEffect = false,
    this.keyGapHorizontalDp = 2.5,
    this.keyGapVerticalDp = 3.0,
  });

  factory FeedbackSettings.fromJson(Json? j) {
    if (j == null) return const FeedbackSettings();
    double d(String k, double def, double min, double max) {
      final v = j[k];
      return v is num && v.isFinite ? v.toDouble().clamp(min, max).toDouble() : def;
    }

    return FeedbackSettings(
      vibrationMode: VibrationMode.fromWire(j['vibration_mode']),
      vibrationLevel: ((j['vibration_level'] as num?)?.toInt() ?? 6).clamp(0, 10),
      vibrationIgnoreSystem: j['vibration_ignore_system'] as bool? ?? true,
      soundEnabled: j['sound_enabled'] as bool? ?? false,
      soundVolume: d('sound_volume', 0.5, 0.05, 1.0),
      showKeyPopup: j['show_key_popup'] as bool? ?? true,
      keyBorderStroke: j['key_border_stroke'] as bool? ?? false,
      rippleEffect: j['ripple_effect'] as bool? ?? false,
      keyGapHorizontalDp: d('key_gap_horizontal_dp', 2.5, 0.0, 8.0),
      keyGapVerticalDp: d('key_gap_vertical_dp', 3.0, 0.0, 8.0),
    );
  }

  Json toJson() => {
        'vibration_mode': vibrationMode.wire,
        'vibration_level': vibrationLevel,
        'vibration_ignore_system': vibrationIgnoreSystem,
        'sound_enabled': soundEnabled,
        'sound_volume': soundVolume,
        'show_key_popup': showKeyPopup,
        'key_border_stroke': keyBorderStroke,
        'ripple_effect': rippleEffect,
        'key_gap_horizontal_dp': keyGapHorizontalDp,
        'key_gap_vertical_dp': keyGapVerticalDp,
      };

  FeedbackSettings copyWith({
    VibrationMode? vibrationMode,
    int? vibrationLevel,
    bool? vibrationIgnoreSystem,
    bool? soundEnabled,
    double? soundVolume,
    bool? showKeyPopup,
    bool? keyBorderStroke,
    bool? rippleEffect,
    double? keyGapHorizontalDp,
    double? keyGapVerticalDp,
  }) {
    return FeedbackSettings(
      vibrationMode: vibrationMode ?? this.vibrationMode,
      vibrationLevel: (vibrationLevel ?? this.vibrationLevel).clamp(0, 10),
      vibrationIgnoreSystem: vibrationIgnoreSystem ?? this.vibrationIgnoreSystem,
      soundEnabled: soundEnabled ?? this.soundEnabled,
      soundVolume: (soundVolume ?? this.soundVolume).clamp(0.05, 1.0).toDouble(),
      showKeyPopup: showKeyPopup ?? this.showKeyPopup,
      keyBorderStroke: keyBorderStroke ?? this.keyBorderStroke,
      rippleEffect: rippleEffect ?? this.rippleEffect,
      keyGapHorizontalDp: (keyGapHorizontalDp ?? this.keyGapHorizontalDp).clamp(0.0, 8.0).toDouble(),
      keyGapVerticalDp: (keyGapVerticalDp ?? this.keyGapVerticalDp).clamp(0.0, 8.0).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FeedbackSettings &&
          vibrationMode == other.vibrationMode &&
          vibrationLevel == other.vibrationLevel &&
          vibrationIgnoreSystem == other.vibrationIgnoreSystem &&
          soundEnabled == other.soundEnabled &&
          soundVolume == other.soundVolume &&
          showKeyPopup == other.showKeyPopup &&
          keyBorderStroke == other.keyBorderStroke &&
          rippleEffect == other.rippleEffect &&
          keyGapHorizontalDp == other.keyGapHorizontalDp &&
          keyGapVerticalDp == other.keyGapVerticalDp;

  @override
  int get hashCode => Object.hash(
        vibrationMode,
        vibrationLevel,
        vibrationIgnoreSystem,
        soundEnabled,
        soundVolume,
        showKeyPopup,
        keyBorderStroke,
        rippleEffect,
        keyGapHorizontalDp,
        keyGapVerticalDp,
      );
}

@immutable
class GestureSettings {
  final SymbolGestureMode symbolGestureMode;
  final int longPressDelayMs;
  final bool longPressSpaceVoice;
  final bool doubleSpacePeriod;
  final double swipeUpRatio;
  final double swipeUpDirectionTan;
  final double cursorStepDp;

  const GestureSettings({
    this.symbolGestureMode = SymbolGestureMode.both,
    this.longPressDelayMs = 220,
    this.longPressSpaceVoice = true,
    this.doubleSpacePeriod = false,
    this.swipeUpRatio = 1.0,
    this.swipeUpDirectionTan = 1.5,
    this.cursorStepDp = 12.0,
  });

  bool get allowLongPressBubble => symbolGestureMode != SymbolGestureMode.swipeUpOnly;
  bool get allowSwipeUp => symbolGestureMode != SymbolGestureMode.longPressOnly;

  factory GestureSettings.fromJson(Json? j) {
    if (j == null) return const GestureSettings();
    double d(String k, double def, double min, double max) {
      final v = j[k];
      return v is num && v.isFinite ? v.toDouble().clamp(min, max).toDouble() : def;
    }

    return GestureSettings(
      symbolGestureMode: SymbolGestureMode.fromWire(j['symbol_gesture_mode']),
      longPressSpaceVoice: j['long_press_space_voice'] as bool? ?? true,
      doubleSpacePeriod: j['double_space_period'] == true,
      longPressDelayMs: ((j['long_press_delay_ms'] as num?)?.toInt() ?? 220).clamp(140, 520),
      swipeUpRatio: d('swipe_up_ratio', 1.0, 0.4, 1.5),
      swipeUpDirectionTan: d('swipe_up_direction_tan', 1.5, 0.5, 4.0),
      cursorStepDp: d('cursor_step_dp', 12.0, 6.0, 24.0),
    );
  }

  Json toJson() => {
        'symbol_gesture_mode': symbolGestureMode.wire,
        'long_press_delay_ms': longPressDelayMs,
        'long_press_space_voice': longPressSpaceVoice,
        'double_space_period': doubleSpacePeriod,
        'swipe_up_ratio': swipeUpRatio,
        'swipe_up_direction_tan': swipeUpDirectionTan,
        'cursor_step_dp': cursorStepDp,
      };

  GestureSettings copyWith({
    SymbolGestureMode? symbolGestureMode,
    int? longPressDelayMs,
    bool? longPressSpaceVoice,
    bool? doubleSpacePeriod,
    double? swipeUpRatio,
    double? swipeUpDirectionTan,
    double? cursorStepDp,
  }) {
    return GestureSettings(
      symbolGestureMode: symbolGestureMode ?? this.symbolGestureMode,
      longPressSpaceVoice: longPressSpaceVoice ?? this.longPressSpaceVoice,
      doubleSpacePeriod: doubleSpacePeriod ?? this.doubleSpacePeriod,
      longPressDelayMs: (longPressDelayMs ?? this.longPressDelayMs).clamp(140, 520),
      swipeUpRatio: (swipeUpRatio ?? this.swipeUpRatio).clamp(0.4, 1.5).toDouble(),
      swipeUpDirectionTan: (swipeUpDirectionTan ?? this.swipeUpDirectionTan).clamp(0.5, 4.0).toDouble(),
      cursorStepDp: (cursorStepDp ?? this.cursorStepDp).clamp(6.0, 24.0).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GestureSettings &&
          symbolGestureMode == other.symbolGestureMode &&
          longPressDelayMs == other.longPressDelayMs &&
          longPressSpaceVoice == other.longPressSpaceVoice &&
          doubleSpacePeriod == other.doubleSpacePeriod &&
          swipeUpRatio == other.swipeUpRatio &&
          swipeUpDirectionTan == other.swipeUpDirectionTan &&
          cursorStepDp == other.cursorStepDp;

  @override
  int get hashCode => Object.hash(
        symbolGestureMode,
        longPressDelayMs,
        longPressSpaceVoice,
        doubleSpacePeriod,
        swipeUpRatio,
        swipeUpDirectionTan,
        cursorStepDp,
      );
}

enum ComposingPreviewMode {
  rawPinyin('raw_pinyin', '显示拼音'),
  firstCandidate('first_candidate', '显示首候选'),
  none('none', '关闭');

  const ComposingPreviewMode(this.wire, this.label);
  final String wire;
  final String label;

  static ComposingPreviewMode fromWire(Object? v) {
    if (v is String) {
      for (final mode in values) {
        if (mode.wire == v) return mode;
      }
    }
    return ComposingPreviewMode.rawPinyin;
  }
}

@immutable
class InputBehaviorSettings {
  final ComposingPreviewMode previewMode;
  final bool commitOnSwitch;
  final bool enterFollowsEditorAction;
  final double candidateFontSizeSp;
  final bool showCandidateIndex;
  final bool showCandidateComment;
  final bool showCandidateBorder;
  /// Empty for full Pinyin, otherwise the preset and optional pair overrides.
  final String shuangpin;
  final bool enableAbbreviation;
  final bool enableTypoCorrection;
  final bool enableEmojiCandidates;
  final bool enablePrediction;
  /// Idle pause duration before showing contextual next-word predictions (0 = immediate).
  final int idlePredictionDelayMs;
  final bool halfWidthPunctuation;
  final bool fuzzyZhZ;
  final bool fuzzyChC;
  final bool fuzzyShS;
  final bool fuzzyAnAng;
  final bool fuzzyEnEng;
  final bool fuzzyInIng;
  final bool fuzzyNL;

  const InputBehaviorSettings({
    this.previewMode = ComposingPreviewMode.rawPinyin,
    this.commitOnSwitch = true,
    this.enterFollowsEditorAction = true,
    this.candidateFontSizeSp = 19.0,
    this.showCandidateIndex = false,
    this.showCandidateComment = false,
    this.showCandidateBorder = false,
    this.shuangpin = '',
    this.enableAbbreviation = true,
    this.enableTypoCorrection = true,
    this.enableEmojiCandidates = true,
    this.enablePrediction = true,
    this.idlePredictionDelayMs = 350,
    this.halfWidthPunctuation = false,
    this.fuzzyZhZ = true,
    this.fuzzyChC = true,
    this.fuzzyShS = true,
    this.fuzzyAnAng = true,
    this.fuzzyEnEng = true,
    this.fuzzyInIng = true,
    this.fuzzyNL = true,
  });

  Json toEngineConfigPatch() => {
        'shuangpin': shuangpin,
        'enable_abbreviation': enableAbbreviation,
        'enable_typo_correction': enableTypoCorrection,
        'enable_emoji_candidates': enableEmojiCandidates,
        'enable_prediction': enablePrediction,
        'defer_idle_prediction': idlePredictionDelayMs > 0,
        'fuzzy': {
          'zh_z': fuzzyZhZ,
          'ch_c': fuzzyChC,
          'sh_s': fuzzyShS,
          'an_ang': fuzzyAnAng,
          'en_eng': fuzzyEnEng,
          'in_ing': fuzzyInIng,
          'n_l': fuzzyNL,
        },
      };

  factory InputBehaviorSettings.fromJson(Json? j) {
    if (j == null) return const InputBehaviorSettings();
    final fontSize = j['candidate_font_size_sp'];
    final idleDelay = j['idle_prediction_delay_ms'];
    final scheme = j['shuangpin'];
    return InputBehaviorSettings(
      previewMode: ComposingPreviewMode.fromWire(j['preview_mode']),
      commitOnSwitch: j['commit_on_switch'] as bool? ?? true,
      enterFollowsEditorAction: j['enter_follows_editor_action'] as bool? ?? true,
      candidateFontSizeSp:
          fontSize is num && fontSize.isFinite ? fontSize.toDouble().clamp(15.0, 24.0).toDouble() : 19.0,
      showCandidateIndex: j['show_candidate_index'] as bool? ?? false,
      showCandidateComment: j['show_candidate_comment'] as bool? ?? false,
      showCandidateBorder: j['show_candidate_border'] as bool? ?? false,
      shuangpin: scheme is String && scheme.length <= 8192 ? scheme : '',
      enableAbbreviation: j['enable_abbreviation'] as bool? ?? true,
      enableTypoCorrection: j['enable_typo_correction'] as bool? ?? true,
      enableEmojiCandidates: j['enable_emoji_candidates'] as bool? ?? true,
      enablePrediction: j['enable_prediction'] as bool? ?? true,
      idlePredictionDelayMs:
          idleDelay is num && idleDelay.isFinite ? idleDelay.round().clamp(0, 1500) : 350,
      halfWidthPunctuation: j['half_width_punctuation'] as bool? ?? false,
      fuzzyZhZ: j['fuzzy_zh_z'] as bool? ?? true,
      fuzzyChC: j['fuzzy_ch_c'] as bool? ?? true,
      fuzzyShS: j['fuzzy_sh_s'] as bool? ?? true,
      fuzzyAnAng: j['fuzzy_an_ang'] as bool? ?? true,
      fuzzyEnEng: j['fuzzy_en_eng'] as bool? ?? true,
      fuzzyInIng: j['fuzzy_in_ing'] as bool? ?? true,
      fuzzyNL: j['fuzzy_n_l'] as bool? ?? true,
    );
  }

  Json toJson() => {
        'preview_mode': previewMode.wire,
        'commit_on_switch': commitOnSwitch,
        'enter_follows_editor_action': enterFollowsEditorAction,
        'candidate_font_size_sp': candidateFontSizeSp,
        'show_candidate_index': showCandidateIndex,
        'show_candidate_comment': showCandidateComment,
        'show_candidate_border': showCandidateBorder,
        'shuangpin': shuangpin,
        'enable_abbreviation': enableAbbreviation,
        'enable_typo_correction': enableTypoCorrection,
        'enable_emoji_candidates': enableEmojiCandidates,
        'enable_prediction': enablePrediction,
        'idle_prediction_delay_ms': idlePredictionDelayMs,
        'half_width_punctuation': halfWidthPunctuation,
        'fuzzy_zh_z': fuzzyZhZ,
        'fuzzy_ch_c': fuzzyChC,
        'fuzzy_sh_s': fuzzyShS,
        'fuzzy_an_ang': fuzzyAnAng,
        'fuzzy_en_eng': fuzzyEnEng,
        'fuzzy_in_ing': fuzzyInIng,
        'fuzzy_n_l': fuzzyNL,
      };

  InputBehaviorSettings copyWith({
    ComposingPreviewMode? previewMode,
    bool? commitOnSwitch,
    bool? enterFollowsEditorAction,
    double? candidateFontSizeSp,
    bool? showCandidateIndex,
    bool? showCandidateComment,
    bool? showCandidateBorder,
    String? shuangpin,
    bool? enableAbbreviation,
    bool? enableTypoCorrection,
    bool? enableEmojiCandidates,
    bool? enablePrediction,
    int? idlePredictionDelayMs,
    bool? halfWidthPunctuation,
    bool? fuzzyZhZ,
    bool? fuzzyChC,
    bool? fuzzyShS,
    bool? fuzzyAnAng,
    bool? fuzzyEnEng,
    bool? fuzzyInIng,
    bool? fuzzyNL,
  }) {
    return InputBehaviorSettings(
      previewMode: previewMode ?? this.previewMode,
      commitOnSwitch: commitOnSwitch ?? this.commitOnSwitch,
      enterFollowsEditorAction: enterFollowsEditorAction ?? this.enterFollowsEditorAction,
      candidateFontSizeSp:
          (candidateFontSizeSp ?? this.candidateFontSizeSp).clamp(15.0, 24.0).toDouble(),
      showCandidateIndex: showCandidateIndex ?? this.showCandidateIndex,
      showCandidateComment: showCandidateComment ?? this.showCandidateComment,
      showCandidateBorder: showCandidateBorder ?? this.showCandidateBorder,
      shuangpin: shuangpin ?? this.shuangpin,
      enableAbbreviation: enableAbbreviation ?? this.enableAbbreviation,
      enableTypoCorrection: enableTypoCorrection ?? this.enableTypoCorrection,
      enableEmojiCandidates: enableEmojiCandidates ?? this.enableEmojiCandidates,
      enablePrediction: enablePrediction ?? this.enablePrediction,
      idlePredictionDelayMs:
          (idlePredictionDelayMs ?? this.idlePredictionDelayMs).clamp(0, 1500),
      halfWidthPunctuation: halfWidthPunctuation ?? this.halfWidthPunctuation,
      fuzzyZhZ: fuzzyZhZ ?? this.fuzzyZhZ,
      fuzzyChC: fuzzyChC ?? this.fuzzyChC,
      fuzzyShS: fuzzyShS ?? this.fuzzyShS,
      fuzzyAnAng: fuzzyAnAng ?? this.fuzzyAnAng,
      fuzzyEnEng: fuzzyEnEng ?? this.fuzzyEnEng,
      fuzzyInIng: fuzzyInIng ?? this.fuzzyInIng,
      fuzzyNL: fuzzyNL ?? this.fuzzyNL,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InputBehaviorSettings &&
          previewMode == other.previewMode &&
          commitOnSwitch == other.commitOnSwitch &&
          enterFollowsEditorAction == other.enterFollowsEditorAction &&
          candidateFontSizeSp == other.candidateFontSizeSp &&
          showCandidateIndex == other.showCandidateIndex &&
          showCandidateComment == other.showCandidateComment &&
          showCandidateBorder == other.showCandidateBorder &&
          shuangpin == other.shuangpin &&
          enableAbbreviation == other.enableAbbreviation &&
          enableTypoCorrection == other.enableTypoCorrection &&
          enableEmojiCandidates == other.enableEmojiCandidates &&
          enablePrediction == other.enablePrediction &&
          idlePredictionDelayMs == other.idlePredictionDelayMs &&
          halfWidthPunctuation == other.halfWidthPunctuation &&
          fuzzyZhZ == other.fuzzyZhZ &&
          fuzzyChC == other.fuzzyChC &&
          fuzzyShS == other.fuzzyShS &&
          fuzzyAnAng == other.fuzzyAnAng &&
          fuzzyEnEng == other.fuzzyEnEng &&
          fuzzyInIng == other.fuzzyInIng &&
          fuzzyNL == other.fuzzyNL;

  @override
  int get hashCode => Object.hash(
        previewMode,
        commitOnSwitch,
        enterFollowsEditorAction,
        candidateFontSizeSp,
        showCandidateIndex,
        showCandidateComment,
        showCandidateBorder,
        Object.hash(shuangpin, enableAbbreviation),
        enableTypoCorrection,
        enableEmojiCandidates,
        enablePrediction,
        idlePredictionDelayMs,
        halfWidthPunctuation,
        fuzzyZhZ,
        fuzzyChC,
        fuzzyShS,
        fuzzyAnAng,
        fuzzyEnEng,
        fuzzyInIng,
        fuzzyNL,
      );
}

@immutable
class ClipboardSettings {
  final bool enabled;
  final int maxItems;
  final int retentionDays;

  const ClipboardSettings({
    this.enabled = true,
    this.maxItems = 50,
    this.retentionDays = 7,
  });

  factory ClipboardSettings.fromJson(Json? j) {
    if (j == null) return const ClipboardSettings();
    return ClipboardSettings(
      enabled: j['enabled'] as bool? ?? true,
      maxItems: ((j['max_items'] as num?)?.toInt() ?? 50).clamp(10, 200),
      retentionDays: ((j['retention_days'] as num?)?.toInt() ?? 7).clamp(1, 90),
    );
  }

  Json toJson() => {
        'enabled': enabled,
        'max_items': maxItems,
        'retention_days': retentionDays,
      };

  ClipboardSettings copyWith({
    bool? enabled,
    int? maxItems,
    int? retentionDays,
  }) {
    return ClipboardSettings(
      enabled: enabled ?? this.enabled,
      maxItems: (maxItems ?? this.maxItems).clamp(10, 200),
      retentionDays: (retentionDays ?? this.retentionDays).clamp(1, 90),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClipboardSettings &&
          enabled == other.enabled &&
          maxItems == other.maxItems &&
          retentionDays == other.retentionDays;

  @override
  int get hashCode => Object.hash(enabled, maxItems, retentionDays);
}

@immutable
class SmsCodeSettings {
  final bool enabled;

  const SmsCodeSettings({this.enabled = false});

  factory SmsCodeSettings.fromJson(Json? j) {
    return SmsCodeSettings(enabled: j?['enabled'] as bool? ?? false);
  }

  Json toJson() => {'enabled': enabled};

  SmsCodeSettings copyWith({bool? enabled}) => SmsCodeSettings(enabled: enabled ?? this.enabled);

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is SmsCodeSettings && enabled == other.enabled;

  @override
  int get hashCode => enabled.hashCode;
}

@immutable
class HandwritingSettings {
  final double strokeWidthDp;
  /// 0 means follow the active theme accent color.
  final int strokeColorArgb;
  final int recognitionDelayMs;
  final bool autoRecognize;
  final bool fullScreenDefault;

  const HandwritingSettings({
    this.strokeWidthDp = 5.5,
    this.strokeColorArgb = 0,
    this.recognitionDelayMs = 550,
    this.autoRecognize = true,
    this.fullScreenDefault = false,
  });

  factory HandwritingSettings.fromJson(Json? j) {
    if (j == null) return const HandwritingSettings();
    return HandwritingSettings(
      strokeWidthDp: ((j['stroke_width_dp'] as num?)?.toDouble() ?? 5.5).clamp(2.0, 12.0),
      strokeColorArgb: (j['stroke_color_argb'] as num?)?.toInt() ?? 0,
      recognitionDelayMs: ((j['recognition_delay_ms'] as num?)?.toInt() ?? 550).clamp(200, 1800),
      autoRecognize: j['auto_recognize'] as bool? ?? true,
      fullScreenDefault: j['full_screen_default'] as bool? ?? false,
    );
  }

  Json toJson() => {
        'stroke_width_dp': strokeWidthDp,
        'stroke_color_argb': strokeColorArgb,
        'recognition_delay_ms': recognitionDelayMs,
        'auto_recognize': autoRecognize,
        'full_screen_default': fullScreenDefault,
      };

  HandwritingSettings copyWith({
    double? strokeWidthDp,
    int? strokeColorArgb,
    int? recognitionDelayMs,
    bool? autoRecognize,
    bool? fullScreenDefault,
  }) {
    return HandwritingSettings(
      strokeWidthDp: (strokeWidthDp ?? this.strokeWidthDp).clamp(2.0, 12.0).toDouble(),
      strokeColorArgb: strokeColorArgb ?? this.strokeColorArgb,
      recognitionDelayMs: (recognitionDelayMs ?? this.recognitionDelayMs).clamp(200, 1800),
      autoRecognize: autoRecognize ?? this.autoRecognize,
      fullScreenDefault: fullScreenDefault ?? this.fullScreenDefault,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HandwritingSettings &&
          strokeWidthDp == other.strokeWidthDp &&
          strokeColorArgb == other.strokeColorArgb &&
          recognitionDelayMs == other.recognitionDelayMs &&
          autoRecognize == other.autoRecognize &&
          fullScreenDefault == other.fullScreenDefault;

  @override
  int get hashCode => Object.hash(
        strokeWidthDp,
        strokeColorArgb,
        recognitionDelayMs,
        autoRecognize,
        fullScreenDefault,
      );
}

enum VoiceVisualStyle {
  waveform('waveform', '声波曲线'),
  spectrum('spectrum', '频谱律动');

  const VoiceVisualStyle(this.wire, this.label);
  final String wire;
  final String label;

  static VoiceVisualStyle fromWire(Object? value) {
    if (value is String) {
      for (final s in values) {
        if (s.wire == value) return s;
      }
    }
    return VoiceVisualStyle.spectrum;
  }
}

@immutable
class VoiceSettings {
  final bool autoPunctuation;
  final int silenceTimeoutMs;
  final bool autoStopOnSilence;
  final VoiceVisualStyle visualStyle;

  const VoiceSettings({
    this.autoPunctuation = true,
    this.silenceTimeoutMs = 2500,
    this.autoStopOnSilence = true,
    this.visualStyle = VoiceVisualStyle.spectrum,
  });

  factory VoiceSettings.fromJson(Json? j) {
    if (j == null) return const VoiceSettings();
    return VoiceSettings(
      autoPunctuation: j['auto_punctuation'] as bool? ?? true,
      silenceTimeoutMs: ((j['silence_timeout_ms'] as num?)?.toInt() ?? 2500).clamp(1200, 8000),
      autoStopOnSilence: j['auto_stop_on_silence'] as bool? ?? true,
      visualStyle: VoiceVisualStyle.fromWire(j['visual_style']),
    );
  }

  Json toJson() => {
        'auto_punctuation': autoPunctuation,
        'silence_timeout_ms': silenceTimeoutMs,
        'auto_stop_on_silence': autoStopOnSilence,
        'visual_style': visualStyle.wire,
      };

  VoiceSettings copyWith({
    bool? autoPunctuation,
    int? silenceTimeoutMs,
    bool? autoStopOnSilence,
    VoiceVisualStyle? visualStyle,
  }) {
    return VoiceSettings(
      autoPunctuation: autoPunctuation ?? this.autoPunctuation,
      silenceTimeoutMs: (silenceTimeoutMs ?? this.silenceTimeoutMs).clamp(1200, 8000),
      autoStopOnSilence: autoStopOnSilence ?? this.autoStopOnSilence,
      visualStyle: visualStyle ?? this.visualStyle,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VoiceSettings &&
          autoPunctuation == other.autoPunctuation &&
          silenceTimeoutMs == other.silenceTimeoutMs &&
          autoStopOnSilence == other.autoStopOnSilence &&
          visualStyle == other.visualStyle;

  @override
  int get hashCode => Object.hash(
        autoPunctuation,
        silenceTimeoutMs,
        autoStopOnSilence,
        visualStyle,
      );
}

@immutable
class OrientationGeometry {
  static const double minHeightDp = 160.0;
  static const double portraitDefaultHeightDp = 352.0;
  static const double landscapeDefaultHeightDp = 256.0;

  static const double minWidthFraction = 0.45;
  static const double maxWidthFraction = 1.0;
  static const double oneHandedDefaultWidthFraction = 0.84;

  static const double floatingMinWidthDp = 180.0;
  static const double floatingMinHeightDp = 160.0;
  static const double floatingEdgeMarginDp = 0.0;
  static const double topSafeClearanceDp = 24.0;

  final double heightDp;
  final double widthFraction;
  final double bottomOffsetDp;
  final KeyboardHorizontalAlign horizontalAlign;
  final bool floatingEnabled;
  final bool floatingAutoLandscape;
  final double floatingWidthDp;
  final double floatingHeightDp;
  final double floatingXFraction;
  final double floatingYFraction;

  const OrientationGeometry({
    required this.heightDp,
    required this.widthFraction,
    required this.bottomOffsetDp,
    required this.horizontalAlign,
    required this.floatingEnabled,
    required this.floatingAutoLandscape,
    required this.floatingWidthDp,
    required this.floatingHeightDp,
    required this.floatingXFraction,
    required this.floatingYFraction,
  });

  const OrientationGeometry.portraitDefault()
      : heightDp = portraitDefaultHeightDp,
        widthFraction = 1.0,
        bottomOffsetDp = 0.0,
        horizontalAlign = KeyboardHorizontalAlign.center,
        floatingEnabled = false,
        floatingAutoLandscape = true,
        floatingWidthDp = 0.0,
        floatingHeightDp = 280.0,
        floatingXFraction = 0.5,
        floatingYFraction = 0.84;

  const OrientationGeometry.landscapeDefault()
      : heightDp = landscapeDefaultHeightDp,
        widthFraction = 1.0,
        bottomOffsetDp = 0.0,
        horizontalAlign = KeyboardHorizontalAlign.center,
        floatingEnabled = true,
        floatingAutoLandscape = true,
        floatingWidthDp = 0.0,
        floatingHeightDp = 208.0,
        floatingXFraction = 0.5,
        floatingYFraction = 0.88;

  bool get isOneHanded =>
      widthFraction < 0.995 && horizontalAlign != KeyboardHorizontalAlign.center;

  bool isEffectivelyFloating({
    required bool isLandscape,
    double smallestWidthDp = 360.0,
    bool sessionDockOverride = false,
  }) {
    if (sessionDockOverride) return false;
    if (floatingEnabled) return true;
    if (isLandscape && floatingAutoLandscape) return true;
    return smallestWidthDp >= 600.0 && floatingAutoLandscape;
  }

  static double adaptiveFloatingWidthDp(double screenWidthDp, {required bool isLandscape}) {
    final ratio = isLandscape ? 0.48 : 0.84;
    final maxSafe = math.max(
      math.min(floatingMinWidthDp, screenWidthDp),
      screenWidthDp - floatingEdgeMarginDp * 2.0,
    );
    return math.min((screenWidthDp * ratio).clamp(floatingMinWidthDp, 440.0), maxSafe);
  }

  double resolvedFloatingWidthDp(double screenWidthDp, {required bool isLandscape}) {
    final maxSafe = math.max(1.0, screenWidthDp - floatingEdgeMarginDp * 2.0);
    final raw = floatingWidthDp > 0.0
        ? floatingWidthDp
        : adaptiveFloatingWidthDp(screenWidthDp, isLandscape: isLandscape);
    return raw.clamp(math.min(floatingMinWidthDp, maxSafe), maxSafe).toDouble();
  }

  OrientationGeometry sanitized({required bool isLandscape}) {
    final defH = isLandscape ? landscapeDefaultHeightDp : portraitDefaultHeightDp;
    double finite(double v, double fallback) => v.isFinite ? v : fallback;
    final rawFloatW = finite(floatingWidthDp, 0.0);
    return OrientationGeometry(
      heightDp: math.max(minHeightDp, finite(heightDp, defH)),
      widthFraction: finite(widthFraction, 1.0).clamp(minWidthFraction, maxWidthFraction).toDouble(),
      bottomOffsetDp: math.max(0.0, finite(bottomOffsetDp, 0.0)),
      horizontalAlign: horizontalAlign,
      floatingEnabled: floatingEnabled,
      floatingAutoLandscape: floatingAutoLandscape,
      floatingWidthDp: rawFloatW <= 0.0 ? 0.0 : math.max(floatingMinWidthDp, rawFloatW),
      floatingHeightDp: math.max(
        floatingMinHeightDp,
        finite(floatingHeightDp, isLandscape ? 208.0 : 280.0),
      ),
      floatingXFraction: finite(floatingXFraction, 0.5).clamp(0.0, 1.0).toDouble(),
      floatingYFraction: finite(floatingYFraction, 0.85).clamp(0.0, 1.0).toDouble(),
    );
  }

  factory OrientationGeometry.fromJson(Json? j, {required bool isLandscape}) {
    final fallback = isLandscape
        ? const OrientationGeometry.landscapeDefault()
        : const OrientationGeometry.portraitDefault();
    if (j == null) return fallback;
    double numOr(String key, double def) {
      final value = j[key];
      return value is num ? value.toDouble() : def;
    }

    return OrientationGeometry(
      heightDp: numOr('height_dp', fallback.heightDp),
      widthFraction: numOr('width_fraction', fallback.widthFraction),
      bottomOffsetDp: numOr('bottom_offset_dp', fallback.bottomOffsetDp),
      horizontalAlign: KeyboardHorizontalAlign.fromWire(j['horizontal_align']),
      floatingEnabled: j['floating_enabled'] as bool? ?? fallback.floatingEnabled,
      floatingAutoLandscape: j['floating_auto_landscape'] as bool? ?? fallback.floatingAutoLandscape,
      floatingWidthDp: numOr('floating_width_dp', fallback.floatingWidthDp),
      floatingHeightDp: numOr('floating_height_dp', fallback.floatingHeightDp),
      floatingXFraction: numOr('floating_x_fraction', fallback.floatingXFraction),
      floatingYFraction: numOr('floating_y_fraction', fallback.floatingYFraction),
    ).sanitized(isLandscape: isLandscape);
  }

  Json toJson() => {
        'height_dp': heightDp,
        'width_fraction': widthFraction,
        'bottom_offset_dp': bottomOffsetDp,
        'horizontal_align': horizontalAlign.wire,
        'floating_enabled': floatingEnabled,
        'floating_auto_landscape': floatingAutoLandscape,
        'floating_width_dp': floatingWidthDp,
        'floating_height_dp': floatingHeightDp,
        'floating_x_fraction': floatingXFraction,
        'floating_y_fraction': floatingYFraction,
      };

  OrientationGeometry copyWith({
    double? heightDp,
    double? widthFraction,
    double? bottomOffsetDp,
    KeyboardHorizontalAlign? horizontalAlign,
    bool? floatingEnabled,
    bool? floatingAutoLandscape,
    double? floatingWidthDp,
    double? floatingHeightDp,
    double? floatingXFraction,
    double? floatingYFraction,
    required bool isLandscape,
  }) {
    return OrientationGeometry(
      heightDp: heightDp ?? this.heightDp,
      widthFraction: widthFraction ?? this.widthFraction,
      bottomOffsetDp: bottomOffsetDp ?? this.bottomOffsetDp,
      horizontalAlign: horizontalAlign ?? this.horizontalAlign,
      floatingEnabled: floatingEnabled ?? this.floatingEnabled,
      floatingAutoLandscape: floatingAutoLandscape ?? this.floatingAutoLandscape,
      floatingWidthDp: floatingWidthDp ?? this.floatingWidthDp,
      floatingHeightDp: floatingHeightDp ?? this.floatingHeightDp,
      floatingXFraction: floatingXFraction ?? this.floatingXFraction,
      floatingYFraction: floatingYFraction ?? this.floatingYFraction,
    ).sanitized(isLandscape: isLandscape);
  }

  Rect resolveFloatingRect({
    required double containerWidth,
    required double containerHeight,
    required bool isLandscape,
    double topInset = 0.0,
    double bottomInset = 0.0,
  }) {
    // Allow floating keyboards to move edge-to-edge across the entire screen
    // without artificial safe-area fences or forced margins.
    final availW = math.max(1.0, containerWidth);
    final availH = math.max(1.0, containerHeight);
    final width =
        resolvedFloatingWidthDp(containerWidth, isLandscape: isLandscape).clamp(1.0, availW).toDouble();
    final height = floatingHeightDp.clamp(math.min(floatingMinHeightDp, availH), availH).toDouble();
    final travelX = math.max(0.0, availW - width);
    final travelY = math.max(0.0, availH - height);
    return Rect.fromLTWH(
      travelX * floatingXFraction,
      travelY * floatingYFraction,
      width,
      height,
    );
  }

  ({Rect rect, double xFraction, double yFraction}) clampDraggedFloating({
    required Rect current,
    required double dx,
    required double dy,
    required double containerWidth,
    required double containerHeight,
    double topInset = 0.0,
    double bottomInset = 0.0,
  }) {
    const minLeft = 0.0;
    final maxLeft = math.max(minLeft, containerWidth - current.width);
    const minTop = 0.0;
    final maxTop = math.max(minTop, containerHeight - current.height);
    final left = (current.left + (dx.isFinite ? dx : 0.0)).clamp(minLeft, maxLeft).toDouble();
    final top = (current.top + (dy.isFinite ? dy : 0.0)).clamp(minTop, maxTop).toDouble();
    final travelX = math.max(0.0, maxLeft - minLeft);
    final travelY = math.max(0.0, maxTop - minTop);
    return (
      rect: Rect.fromLTWH(left, top, current.width, current.height),
      xFraction: travelX > 1e-4 ? ((left - minLeft) / travelX).clamp(0.0, 1.0).toDouble() : 0.5,
      yFraction: travelY > 1e-4 ? ((top - minTop) / travelY).clamp(0.0, 1.0).toDouble() : 0.5,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrientationGeometry &&
          heightDp == other.heightDp &&
          widthFraction == other.widthFraction &&
          bottomOffsetDp == other.bottomOffsetDp &&
          horizontalAlign == other.horizontalAlign &&
          floatingEnabled == other.floatingEnabled &&
          floatingAutoLandscape == other.floatingAutoLandscape &&
          floatingWidthDp == other.floatingWidthDp &&
          floatingHeightDp == other.floatingHeightDp &&
          floatingXFraction == other.floatingXFraction &&
          floatingYFraction == other.floatingYFraction;

  @override
  int get hashCode => Object.hash(
        heightDp,
        widthFraction,
        bottomOffsetDp,
        horizontalAlign,
        floatingEnabled,
        floatingAutoLandscape,
        floatingWidthDp,
        floatingHeightDp,
        floatingXFraction,
        floatingYFraction,
      );
}

@immutable
class KeyboardGeometrySettings {
  final OrientationGeometry portrait;
  final OrientationGeometry landscape;

  const KeyboardGeometrySettings({
    this.portrait = const OrientationGeometry.portraitDefault(),
    this.landscape = const OrientationGeometry.landscapeDefault(),
  });

  OrientationGeometry forOrientation({required bool isLandscape}) =>
      isLandscape ? landscape : portrait;

  KeyboardGeometrySettings updateForOrientation({
    required bool isLandscape,
    required OrientationGeometry geometry,
  }) {
    final clean = geometry.sanitized(isLandscape: isLandscape);
    return isLandscape
        ? KeyboardGeometrySettings(portrait: portrait, landscape: clean)
        : KeyboardGeometrySettings(portrait: clean, landscape: landscape);
  }

  factory KeyboardGeometrySettings.fromJson(Json? j) {
    if (j == null) return const KeyboardGeometrySettings();
    return KeyboardGeometrySettings(
      portrait: OrientationGeometry.fromJson(j['portrait'] as Json?, isLandscape: false),
      landscape: OrientationGeometry.fromJson(j['landscape'] as Json?, isLandscape: true),
    );
  }

  Json toJson() => {
        'portrait': portrait.toJson(),
        'landscape': landscape.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyboardGeometrySettings &&
          portrait == other.portrait &&
          landscape == other.landscape;

  @override
  int get hashCode => Object.hash(portrait, landscape);
}

@immutable
class HostDisplayMetrics {
  final double screenWidthDp;
  final double screenHeightDp;
  final bool isLandscape;
  final double smallestWidthDp;
  final double topInsetDp;
  final double bottomInsetDp;
  final double tappableBottomInsetDp;
  final int dynamicSeedArgb;
  final String imeAction;

  const HostDisplayMetrics({
    this.screenWidthDp = 412.0,
    this.screenHeightDp = 915.0,
    this.isLandscape = false,
    this.smallestWidthDp = 412.0,
    this.topInsetDp = 0.0,
    this.bottomInsetDp = 0.0,
    this.tappableBottomInsetDp = 0.0,
    this.dynamicSeedArgb = 0xFF567BCE,
    this.imeAction = 'newline',
  });

  factory HostDisplayMetrics.fromMap(Map<Object?, Object?> map) {
    double d(String key, double def) {
      final v = map[key];
      return v is num && v.isFinite ? v.toDouble() : def;
    }

    return HostDisplayMetrics(
      screenWidthDp: d('screenWidthDp', 412.0),
      screenHeightDp: d('screenHeightDp', 915.0),
      isLandscape: map['isLandscape'] as bool? ?? false,
      smallestWidthDp: d('smallestWidthDp', 412.0),
      topInsetDp: d('topInsetDp', 0.0),
      bottomInsetDp: d('bottomInsetDp', 0.0),
      tappableBottomInsetDp: d('tappableBottomInsetDp', 0.0),
      dynamicSeedArgb: (map['dynamicSeedArgb'] as num?)?.toInt() ?? 0xFF567BCE,
      imeAction: map['imeAction']?.toString() ?? 'newline',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostDisplayMetrics &&
          screenWidthDp == other.screenWidthDp &&
          screenHeightDp == other.screenHeightDp &&
          isLandscape == other.isLandscape &&
          smallestWidthDp == other.smallestWidthDp &&
          topInsetDp == other.topInsetDp &&
          bottomInsetDp == other.bottomInsetDp &&
          tappableBottomInsetDp == other.tappableBottomInsetDp &&
          dynamicSeedArgb == other.dynamicSeedArgb &&
          imeAction == other.imeAction;

  @override
  int get hashCode => Object.hash(
        screenWidthDp,
        screenHeightDp,
        isLandscape,
        smallestWidthDp,
        topInsetDp,
        bottomInsetDp,
        tappableBottomInsetDp,
        dynamicSeedArgb,
        imeAction,
      );
}

@immutable
class BoximeSettings {
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final bool incognito;
  final List<String> incognitoPackages;
  final ThemeStyle themeStyle;
  final String selectedThemeId;
  final BoximeThemeMode darkMode;
  final List<CustomThemeSpec> customThemes;
  final KeyboardKind chineseSlot;
  final LayoutPreferences layoutPreferences;
  final ToolbarSettings toolbar;
  final NavBarSettings navBar;
  final FeedbackSettings feedback;
  final GestureSettings gesture;
  final InputBehaviorSettings inputBehavior;
  final ClipboardSettings clipboard;
  final SmsCodeSettings smsCode;
  final HandwritingSettings handwriting;
  final VoiceSettings voice;
  final KeyboardGeometrySettings geometry;

  const BoximeSettings({
    this.schemaVersion = currentSchemaVersion,
    this.incognito = false,
    this.incognitoPackages = const [],
    this.themeStyle = ThemeStyle.craft,
    this.selectedThemeId = BuiltinThemePresets.craftId,
    this.darkMode = BoximeThemeMode.system,
    this.customThemes = const [],
    this.chineseSlot = KeyboardKind.t9,
    this.layoutPreferences = const LayoutPreferences(),
    this.toolbar = const ToolbarSettings(),
    this.navBar = const NavBarSettings(),
    this.feedback = const FeedbackSettings(),
    this.gesture = const GestureSettings(),
    this.inputBehavior = const InputBehaviorSettings(),
    this.clipboard = const ClipboardSettings(),
    this.smsCode = const SmsCodeSettings(),
    this.handwriting = const HandwritingSettings(),
    this.voice = const VoiceSettings(),
    this.geometry = const KeyboardGeometrySettings(),
  });

  bool resolveDark(bool platformDark) => switch (darkMode) {
        BoximeThemeMode.system => platformDark,
        BoximeThemeMode.light => false,
        BoximeThemeMode.dark => true,
      };

  static ThemeStyle _parseThemeStyle(Object? raw) {
    if (raw is String) {
      for (final style in ThemeStyle.values) {
        if (style.wire == raw || style.name == raw) return style;
      }
    }
    return ThemeStyle.craft;
  }

  static KeyboardKind _parseChineseSlot(Object? raw) {
    if (raw == 'qwerty') return KeyboardKind.qwerty;
    if (raw == 'handwriting') return KeyboardKind.handwriting;
    return KeyboardKind.t9;
  }

  static final _packageName = RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$');

  static bool validPackageName(String name) => name.length <= 255 && _packageName.hasMatch(name);

  static List<String> _packageList(Object? value) {
    if (value is! List) return const [];
    return List.unmodifiable(
      value.whereType<String>().map((s) => s.trim()).where(validPackageName).toSet(),
    );
  }

  factory BoximeSettings.fromJson(Json? j) {
    if (j == null) return const BoximeSettings();
    final appearance = j['appearance'] as Json?;
    final input = j['input'] as Json?;
    final layoutJson = input?['layout_preferences'] as Json?;
    final style = _parseThemeStyle(appearance?['theme_style']);
    final rawThemes = appearance?['custom_themes'];
    final customThemes = <CustomThemeSpec>[];
    if (rawThemes is List) {
      for (final entry in rawThemes) {
        if (entry is Json) customThemes.add(CustomThemeSpec.fromJson(entry));
      }
    }
    final rawSelectedId = appearance?['selected_theme_id'] as String?;
    final selectedId = (rawSelectedId != null && rawSelectedId.isNotEmpty)
        ? rawSelectedId
        : style.wire;
    return BoximeSettings(
      schemaVersion: (j['schema_version'] as num?)?.toInt() ?? currentSchemaVersion,
      incognito: j['incognito'] == true,
      incognitoPackages: _packageList(j['incognito_packages']),
      themeStyle: style,
      selectedThemeId: selectedId,
      darkMode: BoximeThemeMode.fromWire(appearance?['dark_mode']),
      customThemes: List.unmodifiable(customThemes),
      chineseSlot: _parseChineseSlot(input?['chinese_layout']),
      layoutPreferences:
          layoutJson == null ? const LayoutPreferences() : LayoutPreferences.fromJson(layoutJson),
      toolbar: ToolbarSettings.fromJson(j['toolbar'] as Json?),
      navBar: NavBarSettings.fromJson(j['nav_bar'] as Json?),
      feedback: FeedbackSettings.fromJson(j['feedback'] as Json?),
      gesture: GestureSettings.fromJson(j['gesture'] as Json?),
      inputBehavior: InputBehaviorSettings.fromJson(j['input_behavior'] as Json?),
      clipboard: ClipboardSettings.fromJson(j['clipboard'] as Json?),
      smsCode: SmsCodeSettings.fromJson(j['sms_code'] as Json?),
      handwriting: HandwritingSettings.fromJson(j['handwriting'] as Json?),
      voice: VoiceSettings.fromJson(j['voice'] as Json?),
      geometry: KeyboardGeometrySettings.fromJson(j['geometry'] as Json?),
    );
  }

  Json toJson() => {
        'schema_version': schemaVersion,
        'incognito': incognito,
        'incognito_packages': incognitoPackages,
        'appearance': {
          'theme_style': themeStyle.wire,
          'selected_theme_id': selectedThemeId,
          'dark_mode': darkMode.wire,
          'custom_themes': [for (final t in customThemes) t.toJson()],
        },
        'input': {
          'chinese_layout': switch (chineseSlot) {
            KeyboardKind.qwerty => 'qwerty',
            KeyboardKind.handwriting => 'handwriting',
            _ => 't9',
          },
          'layout_preferences': layoutPreferences.toJson(),
        },
        'toolbar': toolbar.toJson(),
        'nav_bar': navBar.toJson(),
        'feedback': feedback.toJson(),
        'gesture': gesture.toJson(),
        'input_behavior': inputBehavior.toJson(),
        'clipboard': clipboard.toJson(),
        'sms_code': smsCode.toJson(),
        'handwriting': handwriting.toJson(),
        'voice': voice.toJson(),
        'geometry': geometry.toJson(),
      };

  BoximeSettings copyWith({
    bool? incognito,
    List<String>? incognitoPackages,
    ThemeStyle? themeStyle,
    String? selectedThemeId,
    BoximeThemeMode? darkMode,
    List<CustomThemeSpec>? customThemes,
    KeyboardKind? chineseSlot,
    LayoutPreferences? layoutPreferences,
    ToolbarSettings? toolbar,
    NavBarSettings? navBar,
    FeedbackSettings? feedback,
    GestureSettings? gesture,
    InputBehaviorSettings? inputBehavior,
    ClipboardSettings? clipboard,
    SmsCodeSettings? smsCode,
    HandwritingSettings? handwriting,
    VoiceSettings? voice,
    KeyboardGeometrySettings? geometry,
  }) {
    final safeSlot = chineseSlot == KeyboardKind.qwerty ||
            chineseSlot == KeyboardKind.t9 ||
            chineseSlot == KeyboardKind.handwriting
        ? chineseSlot!
        : this.chineseSlot;
    final nextStyle = themeStyle ?? this.themeStyle;
    final nextSelectedId = selectedThemeId ??
        (themeStyle != null ? themeStyle.wire : this.selectedThemeId);
    return BoximeSettings(
      schemaVersion: schemaVersion,
      incognito: incognito ?? this.incognito,
      incognitoPackages: incognitoPackages == null
          ? this.incognitoPackages
          : _packageList(incognitoPackages),
      themeStyle: nextStyle,
      selectedThemeId: nextSelectedId,
      darkMode: darkMode ?? this.darkMode,
      customThemes: customThemes == null ? this.customThemes : List.unmodifiable(customThemes),
      chineseSlot: safeSlot,
      layoutPreferences: layoutPreferences ?? this.layoutPreferences,
      toolbar: toolbar ?? this.toolbar,
      navBar: navBar ?? this.navBar,
      feedback: feedback ?? this.feedback,
      gesture: gesture ?? this.gesture,
      inputBehavior: inputBehavior ?? this.inputBehavior,
      clipboard: clipboard ?? this.clipboard,
      smsCode: smsCode ?? this.smsCode,
      handwriting: handwriting ?? this.handwriting,
      voice: voice ?? this.voice,
      geometry: geometry ?? this.geometry,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BoximeSettings &&
          schemaVersion == other.schemaVersion &&
          incognito == other.incognito &&
          listEquals(incognitoPackages, other.incognitoPackages) &&
          themeStyle == other.themeStyle &&
          selectedThemeId == other.selectedThemeId &&
          darkMode == other.darkMode &&
          listEquals(customThemes, other.customThemes) &&
          chineseSlot == other.chineseSlot &&
          _layoutPrefsEqual(layoutPreferences, other.layoutPreferences) &&
          toolbar == other.toolbar &&
          navBar == other.navBar &&
          feedback == other.feedback &&
          gesture == other.gesture &&
          inputBehavior == other.inputBehavior &&
          clipboard == other.clipboard &&
          smsCode == other.smsCode &&
          handwriting == other.handwriting &&
          voice == other.voice &&
          geometry == other.geometry;

  @override
  int get hashCode => Object.hash(
        Object.hash(schemaVersion, incognito, Object.hashAll(incognitoPackages)),
        themeStyle,
        selectedThemeId,
        darkMode,
        Object.hashAll(customThemes),
        chineseSlot,
        layoutPreferences.schemaSwitchOnRight,
        layoutPreferences.showDot,
        layoutPreferences.showComma,
        toolbar,
        navBar,
        feedback,
        gesture,
        inputBehavior,
        clipboard,
        smsCode,
        handwriting,
        voice,
        geometry,
      );

  static bool _layoutPrefsEqual(LayoutPreferences a, LayoutPreferences b) {
    return a.schemaSwitchOnRight == b.schemaSwitchOnRight &&
        a.showDot == b.showDot &&
        a.showComma == b.showComma &&
        mapEquals(a.qwertyAltSymbols, b.qwertyAltSymbols) &&
        mapEquals(a.t9LetterGroups, b.t9LetterGroups) &&
        listEquals(a.t9SidebarSymbols, b.t9SidebarSymbols) &&
        listEquals(a.numberSidebarSymbols, b.numberSidebarSymbols);
  }
}

/// Validated export / import codec for settings backup sharing.
class SettingsBackupCodec {
  static const formatTag = 'boxime-settings';
  static const maxSupportedVersion = 1;

  static String exportJson(BoximeSettings settings) {
    final envelope = {
      'format': formatTag,
      'version': BoximeSettings.currentSchemaVersion,
      'exported_at_ms': DateTime.now().millisecondsSinceEpoch,
      'settings': settings.toJson(),
    };
    return const JsonEncoder.withIndent('  ').convert(envelope);
  }

  static ({BoximeSettings? settings, String? error}) parseAndValidate(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return (settings: null, error: '无效的备份格式：顶层必须是 JSON 对象');
      }
      if (decoded['format'] != formatTag) {
        return (settings: null, error: '不是有效的纸箱输入法设置备份文件');
      }
      final version = (decoded['version'] as num?)?.toInt();
      if (version == null || version < 1 || version > maxSupportedVersion) {
        return (settings: null, error: '不支持的备份版本号：$version');
      }
      final body = decoded['settings'];
      if (body is! Map<String, dynamic>) {
        return (settings: null, error: '备份文件中缺少 settings 数据块');
      }
      return (settings: BoximeSettings.fromJson(body), error: null);
    } on FormatException catch (e) {
      return (settings: null, error: 'JSON 语法错误：${e.message}');
    } catch (e) {
      return (settings: null, error: '解析失败：$e');
    }
  }
}
