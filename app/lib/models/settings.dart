import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart';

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
  layoutSwitch('layout_switch', '切换布局', '布局', true),
  clipboard('clipboard', '剪贴板', '剪贴板', true),
  resize('resize', '调整大小', '调大小', true),
  floating('floating', '悬浮键盘', '悬浮', true),
  oneHanded('one_handed', '单手模式', '单手', true),
  symbol('symbol', '符号', '符号', true),
  number('number', '数字键盘', '数字', true),
  theme('theme', '主题风格', '主题', true),
  voice('voice', '离线语音', '语音', false),
  handwriting('handwriting', '手写输入', '手写', false),
  settings('settings', '输入法设置', '设置', true),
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
    BoximeToolId.layoutSwitch,
    BoximeToolId.clipboard,
    BoximeToolId.resize,
    BoximeToolId.floating,
    BoximeToolId.symbol,
    BoximeToolId.settings,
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

@immutable
class OrientationGeometry {
  static const double minHeightDp = 160.0;
  static const double portraitDefaultHeightDp = 352.0;
  static const double landscapeDefaultHeightDp = 256.0;

  static const double minWidthFraction = 0.45;
  static const double maxWidthFraction = 1.0;
  static const double oneHandedDefaultWidthFraction = 0.84;

  static const double floatingMinWidthDp = 220.0;
  static const double floatingMinHeightDp = 180.0;
  static const double floatingEdgeMarginDp = 6.0;
  static const double topSafeClearanceDp = 24.0;

  final double heightDp;
  final double widthFraction;
  final double bottomOffsetDp;
  final KeyboardHorizontalAlign horizontalAlign;
  final bool floatingEnabled;
  final bool floatingAutoLandscape;

  /// `0.0` uses adaptive width derived from screen width.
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
        floatingHeightDp = 300.0,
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
        floatingHeightDp = 232.0,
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
        finite(floatingHeightDp, isLandscape ? 232.0 : 300.0),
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

  /// Resolves the floating card rect inside a container of size `(width, height)`.
  Rect resolveFloatingRect({
    required double containerWidth,
    required double containerHeight,
    required bool isLandscape,
    double topInset = 0.0,
    double bottomInset = 0.0,
  }) {
    const margin = floatingEdgeMarginDp;
    final availW = math.max(1.0, containerWidth - margin * 2.0);
    final availH = math.max(1.0, containerHeight - topInset - bottomInset - margin * 2.0);
    final width =
        resolvedFloatingWidthDp(containerWidth, isLandscape: isLandscape).clamp(1.0, availW).toDouble();
    final height = floatingHeightDp.clamp(math.min(floatingMinHeightDp, availH), availH).toDouble();
    final travelX = math.max(0.0, availW - width);
    final travelY = math.max(0.0, availH - height);
    return Rect.fromLTWH(
      margin + travelX * floatingXFraction,
      topInset + margin + travelY * floatingYFraction,
      width,
      height,
    );
  }

  /// Clamps a dragged floating rect inside safe bounds and returns new normalized fractions.
  ({Rect rect, double xFraction, double yFraction}) clampDraggedFloating({
    required Rect current,
    required double dx,
    required double dy,
    required double containerWidth,
    required double containerHeight,
    double topInset = 0.0,
    double bottomInset = 0.0,
  }) {
    const margin = floatingEdgeMarginDp;
    final minLeft = margin;
    final maxLeft = math.max(minLeft, containerWidth - margin - current.width);
    final minTop = topInset + margin;
    final maxTop = math.max(minTop, containerHeight - bottomInset - margin - current.height);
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

  const HostDisplayMetrics({
    this.screenWidthDp = 412.0,
    this.screenHeightDp = 915.0,
    this.isLandscape = false,
    this.smallestWidthDp = 412.0,
    this.topInsetDp = 0.0,
    this.bottomInsetDp = 0.0,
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
          bottomInsetDp == other.bottomInsetDp;

  @override
  int get hashCode => Object.hash(
        screenWidthDp,
        screenHeightDp,
        isLandscape,
        smallestWidthDp,
        topInsetDp,
        bottomInsetDp,
      );
}

@immutable
class NavBarSettings {
  final NavBarAction leftAction;
  final NavBarAction rightAction;

  const NavBarSettings({
    this.leftAction = NavBarAction.switchIme,
    this.rightAction = NavBarAction.clipboard,
  });

  factory NavBarSettings.fromJson(Json? j) {
    if (j == null) return const NavBarSettings();
    return NavBarSettings(
      leftAction: NavBarAction.fromWire(j['left_action'], fallback: NavBarAction.switchIme),
      rightAction: NavBarAction.fromWire(j['right_action'], fallback: NavBarAction.clipboard),
    );
  }

  Json toJson() => {
        'left_action': leftAction.wire,
        'right_action': rightAction.wire,
      };

  NavBarSettings copyWith({
    NavBarAction? leftAction,
    NavBarAction? rightAction,
  }) {
    return NavBarSettings(
      leftAction: leftAction ?? this.leftAction,
      rightAction: rightAction ?? this.rightAction,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NavBarSettings &&
          leftAction == other.leftAction &&
          rightAction == other.rightAction;

  @override
  int get hashCode => Object.hash(leftAction, rightAction);
}

enum NavBarAction {
  switchIme('switch_ime', '切换输入法'),
  clipboard('clipboard', '剪贴板'),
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
class BoximeSettings {
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final ThemeStyle themeStyle;
  final BoximeThemeMode darkMode;
  final KeyboardKind chineseSlot;
  final LayoutPreferences layoutPreferences;
  final ToolbarSettings toolbar;
  final NavBarSettings navBar;
  final ClipboardSettings clipboard;
  final KeyboardGeometrySettings geometry;

  const BoximeSettings({
    this.schemaVersion = currentSchemaVersion,
    this.themeStyle = ThemeStyle.craft,
    this.darkMode = BoximeThemeMode.system,
    this.chineseSlot = KeyboardKind.t9,
    this.layoutPreferences = const LayoutPreferences(),
    this.toolbar = const ToolbarSettings(),
    this.navBar = const NavBarSettings(),
    this.clipboard = const ClipboardSettings(),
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
    return KeyboardKind.t9;
  }

  factory BoximeSettings.fromJson(Json? j) {
    if (j == null) return const BoximeSettings();
    final appearance = j['appearance'] as Json?;
    final input = j['input'] as Json?;
    final layoutJson = input?['layout_preferences'] as Json?;
    return BoximeSettings(
      schemaVersion: (j['schema_version'] as num?)?.toInt() ?? currentSchemaVersion,
      themeStyle: _parseThemeStyle(appearance?['theme_style']),
      darkMode: BoximeThemeMode.fromWire(appearance?['dark_mode']),
      chineseSlot: _parseChineseSlot(input?['chinese_layout']),
      layoutPreferences:
          layoutJson == null ? const LayoutPreferences() : LayoutPreferences.fromJson(layoutJson),
      toolbar: ToolbarSettings.fromJson(j['toolbar'] as Json?),
      navBar: NavBarSettings.fromJson(j['nav_bar'] as Json?),
      clipboard: ClipboardSettings.fromJson(j['clipboard'] as Json?),
      geometry: KeyboardGeometrySettings.fromJson(j['geometry'] as Json?),
    );
  }

  Json toJson() => {
        'schema_version': schemaVersion,
        'appearance': {
          'theme_style': themeStyle.wire,
          'dark_mode': darkMode.wire,
        },
        'input': {
          'chinese_layout': chineseSlot == KeyboardKind.qwerty ? 'qwerty' : 't9',
          'layout_preferences': layoutPreferences.toJson(),
        },
        'toolbar': toolbar.toJson(),
        'nav_bar': navBar.toJson(),
        'clipboard': clipboard.toJson(),
        'geometry': geometry.toJson(),
      };

  BoximeSettings copyWith({
    ThemeStyle? themeStyle,
    BoximeThemeMode? darkMode,
    KeyboardKind? chineseSlot,
    LayoutPreferences? layoutPreferences,
    ToolbarSettings? toolbar,
    NavBarSettings? navBar,
    ClipboardSettings? clipboard,
    KeyboardGeometrySettings? geometry,
  }) {
    final safeSlot = chineseSlot == KeyboardKind.qwerty
        ? KeyboardKind.qwerty
        : chineseSlot == KeyboardKind.t9
            ? KeyboardKind.t9
            : this.chineseSlot;
    return BoximeSettings(
      schemaVersion: schemaVersion,
      themeStyle: themeStyle ?? this.themeStyle,
      darkMode: darkMode ?? this.darkMode,
      chineseSlot: safeSlot,
      layoutPreferences: layoutPreferences ?? this.layoutPreferences,
      toolbar: toolbar ?? this.toolbar,
      navBar: navBar ?? this.navBar,
      clipboard: clipboard ?? this.clipboard,
      geometry: geometry ?? this.geometry,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BoximeSettings &&
          schemaVersion == other.schemaVersion &&
          themeStyle == other.themeStyle &&
          darkMode == other.darkMode &&
          chineseSlot == other.chineseSlot &&
          _layoutPrefsEqual(layoutPreferences, other.layoutPreferences) &&
          toolbar == other.toolbar &&
          navBar == other.navBar &&
          clipboard == other.clipboard &&
          geometry == other.geometry;

  @override
  int get hashCode => Object.hash(
        schemaVersion,
        themeStyle,
        darkMode,
        chineseSlot,
        layoutPreferences.schemaSwitchOnRight,
        layoutPreferences.showDot,
        layoutPreferences.showComma,
        toolbar,
        navBar,
        clipboard,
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
