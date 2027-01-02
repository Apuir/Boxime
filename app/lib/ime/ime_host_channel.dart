import 'dart:async';

import 'package:flutter/services.dart';

import '../models/layout.dart';
import '../models/settings.dart';

abstract interface class EditorHost {
  void commitText(String text);
  void commitSmsCode(String code);
  void setComposingText(String text);
  void finishComposingText();
  void deleteSurroundingText();
  Future<({bool deleted, bool hasMore})> deleteSurroundingTextWithStatus();
  void clearAllText();
  void performEditorAction();
  void performTextEditCommand(String command, {bool extendSelection = false});
  void moveCursor(int steps);
  void performHaptic();
  void requestSwitchIme();
  void dismissKeyboard();
  void openSettingsApp();
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
    bool handwritingFullScreen = false,
    double handwritingDockHeightDp = 152.0,
  });
  void beginFloatingDrag();
  void endFloatingDrag({bool commit = true});
}

abstract interface class RevisableEditor {
  void commitSpace(String text, int generation, String period);
  void commitCandidate(String text, int generation);
  Future<bool> replaceCandidate(int generation, String replacement);
}

class ImeHostChannel implements EditorHost, RevisableEditor {
  @override
  void commitSpace(String text, int generation, String period) =>
      _fire('edit', _edit('commitSpace', {'text': text, 'generation': generation, 'period': period}));

  @override
  void commitCandidate(String text, int generation) =>
      _fire('edit', _edit('commitCandidate', {'text': text, 'generation': generation}));

  @override
  Future<bool> replaceCandidate(int generation, String replacement) async {
    try {
      return await channel.invokeMethod<bool>('edit', _edit('replaceCandidate', {
        'generation': generation, 'replacement': replacement,
      })) == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static const channel = MethodChannel('com.boxime.ime/host');

  int session = 0;
  Map<String, Object?> _edit(String method, [Object? value]) =>
      {'session': session, 'method': method, 'value': value};

  void _fire(String method, [Object? arguments]) {
    if (const {'commitText', 'commitSmsCode', 'setComposingText', 'deleteSurroundingText',
        'clearAllText', 'performEditorAction', 'editorCommand'}.contains(method)) {
      arguments = _edit(method, arguments);
      method = 'edit';
    }
    unawaited(
      channel.invokeMethod<void>(method, arguments).catchError(
        (_) {},
        // The IME FlutterEngine prewarms in Application.onCreate before the
        // InputMethodService registers com.boxime.ime/host.
        test: (error) => error is MissingPluginException,
      ),
    );
  }

  @override
  void commitText(String text) => _fire('commitText', text);

  @override
  void commitSmsCode(String code) => _fire('commitSmsCode', code);

  @override
  void setComposingText(String text) => _fire('setComposingText', text);

  @override
  void finishComposingText() => _fire('edit', _edit('finishComposingText'));

  @override
  void deleteSurroundingText() => _fire('deleteSurroundingText', {'before': 1, 'after': 0});

  @override
  Future<({bool deleted, bool hasMore})> deleteSurroundingTextWithStatus() async {
    try {
      final map = await channel.invokeMapMethod<String, dynamic>(
        'edit',
        _edit('deleteSurroundingText', const {'before': 1, 'after': 0}),
      );
      if (map == null) return (deleted: false, hasMore: false);
      return (
        deleted: map['deleted'] as bool? ?? true,
        hasMore: map['hasMore'] as bool? ?? true,
      );
    } on MissingPluginException {
      return (deleted: false, hasMore: false);
    }
  }

  @override
  void clearAllText() => _fire('clearAllText');

  @override
  void performEditorAction() => _fire('performEditorAction');

  @override
  void performTextEditCommand(String command, {bool extendSelection = false}) =>
      _fire('editorCommand', {'command': command, 'extendSelection': extendSelection});

  @override
  void moveCursor(int steps) => _fire('performEditorAction', {'cursorSteps': steps});

  @override
  void performHaptic() => _fire('performHaptic');

  @override
  void requestSwitchIme() => _fire('requestSwitchIme');

  @override
  void dismissKeyboard() => _fire('dismissKeyboard');

  @override
  void openSettingsApp() => _fire('openSettingsApp');

  void editClipboardItem(String id, ThemePalette palette) =>
      _fire('editClipboardItem', {'id': id, 'palette': palette.toJson()});

  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
    bool handwritingFullScreen = false,
    double handwritingDockHeightDp = 152.0,
  }) {
    _fire('syncWindowGeometry', {
      'geometry': geometry.toJson(),
      'resizeEditing': resizeEditing,
      'handwritingFullScreen': handwritingFullScreen,
      'handwritingDockHeightDp': handwritingDockHeightDp,
      'sessionDockOverride': sessionDockOverride,
    });
  }

  @override
  void beginFloatingDrag() => _fire('beginFloatingDrag');

  @override
  void endFloatingDrag({bool commit = true}) => _fire('endFloatingDrag', commit);

  Future<String?> getTextBeforeCursor(int length) async {
    try {
      return await channel.invokeMethod<String>('getTextBeforeCursor', length);
    } on MissingPluginException {
      return null;
    }
  }

  void reportTelemetry(int latencyUs) => _fire('reportTelemetry', {'latency_us': latencyUs});
}
