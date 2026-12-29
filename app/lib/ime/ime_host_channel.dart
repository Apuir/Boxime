import 'dart:async';

import 'package:flutter/services.dart';

import '../models/settings.dart';

abstract interface class EditorHost {
  void commitText(String text);
  void commitSmsCode(String code);
  void setComposingText(String text);
  void deleteSurroundingText();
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
  });
  void beginFloatingDrag();
  void endFloatingDrag({bool commit = true});
}

class ImeHostChannel implements EditorHost {
  static const channel = MethodChannel('com.boxime.ime/host');

  void _fire(String method, [Object? arguments]) {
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
  void deleteSurroundingText() => _fire('deleteSurroundingText', {'before': 1, 'after': 0});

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

  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
  }) {
    _fire('syncWindowGeometry', {
      'geometry': geometry.toJson(),
      'resizeEditing': resizeEditing,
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
