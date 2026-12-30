import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'engine.dart';
import 'layout.dart';

/// User-defined keyboard theme edited via the in-app GUI theme editor.
@immutable
class CustomThemeSpec {
  final String id;
  final String name;
  final int keyboardBg;
  final int keyBg;
  final int functionKeyBg;
  final int keyPressed;
  final int keyText;
  final int hintText;
  final int accent;
  final int accentText;
  final int keyShadow;
  final double cornerRadiusDp;
  final double elevationDp;
  final double keyOpacity;
  final double fontScale;

  const CustomThemeSpec({
    required this.id,
    required this.name,
    required this.keyboardBg,
    required this.keyBg,
    required this.functionKeyBg,
    required this.keyPressed,
    required this.keyText,
    required this.hintText,
    required this.accent,
    required this.accentText,
    required this.keyShadow,
    this.cornerRadiusDp = 11.0,
    this.elevationDp = 1.0,
    this.keyOpacity = 1.0,
    this.fontScale = 1.0,
  });

  factory CustomThemeSpec.fromPalette({
    required String id,
    required String name,
    required ThemePalette palette,
  }) {
    return CustomThemeSpec(
      id: id,
      name: name,
      keyboardBg: palette.keyboardBg.toARGB32(),
      keyBg: palette.keyBg.toARGB32(),
      functionKeyBg: palette.functionKeyBg.toARGB32(),
      keyPressed: palette.keyPressed.toARGB32(),
      keyText: palette.keyText.toARGB32(),
      hintText: palette.hintText.toARGB32(),
      accent: palette.accent.toARGB32(),
      accentText: palette.accentText.toARGB32(),
      keyShadow: palette.keyShadow.toARGB32(),
      cornerRadiusDp: palette.cornerRadiusDp,
      elevationDp: palette.elevationDp,
    );
  }

  ThemePalette toPalette() {
    Color withKeyAlpha(int argb) => Color(argb).withValues(alpha: keyOpacity.clamp(0.4, 1.0));
    return ThemePalette.direct(
      keyboardBg: Color(keyboardBg),
      keyBg: withKeyAlpha(keyBg),
      functionKeyBg: withKeyAlpha(functionKeyBg),
      keyPressed: Color(keyPressed),
      keyText: Color(keyText),
      hintText: Color(hintText),
      accent: Color(accent),
      accentText: Color(accentText),
      keyShadow: Color(keyShadow),
      cornerRadiusDp: cornerRadiusDp.clamp(0.0, 24.0),
      elevationDp: elevationDp.clamp(0.0, 4.0),
    );
  }

  factory CustomThemeSpec.fromJson(Json j) {
    int col(String key, int fallback) {
      final v = j[key];
      if (v is int) return v;
      if (v is String) {
        final cleaned = v.replaceFirst('#', '');
        final parsed = int.tryParse(cleaned, radix: 16);
        if (parsed != null) {
          return cleaned.length <= 6 ? (0xFF000000 | parsed) : parsed;
        }
      }
      return fallback;
    }

    double dbl(String key, double fallback, double min, double max) {
      final v = j[key];
      if (v is num && v.isFinite) return v.toDouble().clamp(min, max).toDouble();
      return fallback;
    }

    return CustomThemeSpec(
      id: (j['id'] as String?)?.trim().isNotEmpty == true
          ? (j['id'] as String).trim()
          : 'custom_${DateTime.now().millisecondsSinceEpoch}',
      name: (j['name'] as String?)?.trim().isNotEmpty == true
          ? (j['name'] as String).trim()
          : '自定义主题',
      keyboardBg: col('keyboard_bg', 0xFF171A20),
      keyBg: col('key_bg', 0xFF2B3039),
      functionKeyBg: col('function_key_bg', 0xFF363D48),
      keyPressed: col('key_pressed', 0xFF4B5461),
      keyText: col('key_text', 0xFFFFF9EE),
      hintText: col('hint_text', 0xFFE3DACE),
      accent: col('accent', 0xFFD97724),
      accentText: col('accent_text', 0xFFFFFFFF),
      keyShadow: col('key_shadow', 0xFF0C0E12),
      cornerRadiusDp: dbl('corner_radius_dp', 11.0, 0.0, 24.0),
      elevationDp: dbl('elevation_dp', 1.0, 0.0, 4.0),
      keyOpacity: dbl('key_opacity', 1.0, 0.4, 1.0),
      fontScale: dbl('font_scale', 1.0, 0.8, 1.3),
    );
  }

  Json toJson() => {
        'id': id,
        'name': name,
        'keyboard_bg': keyboardBg,
        'key_bg': keyBg,
        'function_key_bg': functionKeyBg,
        'key_pressed': keyPressed,
        'key_text': keyText,
        'hint_text': hintText,
        'accent': accent,
        'accent_text': accentText,
        'key_shadow': keyShadow,
        'corner_radius_dp': cornerRadiusDp,
        'elevation_dp': elevationDp,
        'key_opacity': keyOpacity,
        'font_scale': fontScale,
      };

  CustomThemeSpec copyWith({
    String? id,
    String? name,
    int? keyboardBg,
    int? keyBg,
    int? functionKeyBg,
    int? keyPressed,
    int? keyText,
    int? hintText,
    int? accent,
    int? accentText,
    int? keyShadow,
    double? cornerRadiusDp,
    double? elevationDp,
    double? keyOpacity,
    double? fontScale,
  }) {
    return CustomThemeSpec(
      id: id ?? this.id,
      name: name ?? this.name,
      keyboardBg: keyboardBg ?? this.keyboardBg,
      keyBg: keyBg ?? this.keyBg,
      functionKeyBg: functionKeyBg ?? this.functionKeyBg,
      keyPressed: keyPressed ?? this.keyPressed,
      keyText: keyText ?? this.keyText,
      hintText: hintText ?? this.hintText,
      accent: accent ?? this.accent,
      accentText: accentText ?? this.accentText,
      keyShadow: keyShadow ?? this.keyShadow,
      cornerRadiusDp: (cornerRadiusDp ?? this.cornerRadiusDp).clamp(0.0, 24.0).toDouble(),
      elevationDp: (elevationDp ?? this.elevationDp).clamp(0.0, 4.0).toDouble(),
      keyOpacity: (keyOpacity ?? this.keyOpacity).clamp(0.4, 1.0).toDouble(),
      fontScale: (fontScale ?? this.fontScale).clamp(0.8, 1.3).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomThemeSpec &&
          id == other.id &&
          name == other.name &&
          keyboardBg == other.keyboardBg &&
          keyBg == other.keyBg &&
          functionKeyBg == other.functionKeyBg &&
          keyPressed == other.keyPressed &&
          keyText == other.keyText &&
          hintText == other.hintText &&
          accent == other.accent &&
          accentText == other.accentText &&
          keyShadow == other.keyShadow &&
          cornerRadiusDp == other.cornerRadiusDp &&
          elevationDp == other.elevationDp &&
          keyOpacity == other.keyOpacity &&
          fontScale == other.fontScale;

  @override
  int get hashCode => Object.hash(
        id,
        name,
        keyboardBg,
        keyBg,
        functionKeyBg,
        keyPressed,
        keyText,
        hintText,
        accent,
        accentText,
        keyShadow,
        cornerRadiusDp,
        elevationDp,
        keyOpacity,
        fontScale,
      );
}

class BuiltinThemePresets {
  static const craftId = 'craft';
  static const warmNightId = 'warm_night';
  static const classicId = 'classic_crisp';
  static const dynamicId = 'dynamic';
  static const amoledId = 'amoled';
  static const lightId = 'light';

  static const allIds = [dynamicId, craftId, warmNightId, classicId, amoledId, lightId];

  static String labelFor(String id, List<CustomThemeSpec> customThemes) {
    return switch (id) {
      dynamicId => '动态取色',
      craftId => '纸箱质感',
      warmNightId => '暖夜纸箱',
      classicId => '经典利落',
      amoledId => '暗夜黑',
      lightId => '素白',
      _ => customThemes.where((t) => t.id == id).firstOrNull?.name ?? '纸箱质感',
    };
  }

  static ThemePalette resolve({
    required String themeId,
    required bool dark,
    required int seedArgb,
    required List<CustomThemeSpec> customThemes,
    required ThemePalette Function(ThemeStyle, bool, {int seed}) nativePalette,
  }) {
    for (final custom in customThemes) {
      if (custom.id == themeId) return custom.toPalette();
    }
    return switch (themeId) {
      dynamicId => nativePalette(ThemeStyle.dynamic, dark, seed: seedArgb),
      classicId => nativePalette(ThemeStyle.classicCrisp, dark, seed: seedArgb),
      warmNightId => const ThemePalette.direct(
          keyboardBg: Color(0xFF14110F),
          keyBg: Color(0xFF2B2623),
          functionKeyBg: Color(0xFF1E1A17),
          keyPressed: Color(0xFF423A35),
          keyText: Color(0xFFF5EFE8),
          hintText: Color(0xFFB8AEA5),
          accent: Color(0xFFF0C6A0),
          accentText: Color(0xFF2A1A0E),
          keyShadow: Color(0xFF0A0807),
          cornerRadiusDp: 12.0,
          elevationDp: 0.0,
        ),
      amoledId => const ThemePalette.direct(
          keyboardBg: Color(0xFF0A0A0A),
          keyBg: Color(0xFF2E2E2E),
          functionKeyBg: Color(0xFF1F1F1F),
          keyPressed: Color(0xFF414141),
          keyText: Color(0xFFE8E8E8),
          hintText: Color(0xFFA0A0A0),
          accent: Color(0xFF3179F7),
          accentText: Color(0xFFFFFFFF),
          keyShadow: Color(0xFF050505),
          cornerRadiusDp: 11.0,
          elevationDp: 0.0,
        ),
      lightId => const ThemePalette.direct(
          keyboardBg: Color(0xFFDCDCDC),
          keyBg: Color(0xFFFFFFFF),
          functionKeyBg: Color(0xFFD0D0D0),
          keyPressed: Color(0xFFE8E8E8),
          keyText: Color(0xFF1A1A1A),
          hintText: Color(0xFF3C3C41),
          accent: Color(0xFF3179F7),
          accentText: Color(0xFFFFFFFF),
          keyShadow: Color(0xFFB5B5B5),
          cornerRadiusDp: 11.0,
          elevationDp: 1.0,
        ),
      _ => nativePalette(ThemeStyle.craft, dark, seed: seedArgb),
    };
  }
}
