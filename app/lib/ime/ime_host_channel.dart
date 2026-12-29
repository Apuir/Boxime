import 'package:flutter/services.dart';

import '../models/settings.dart';

abstract interface class EditorHost {
  void commitText(String text);
  void setComposingText(String text);
  void deleteSurroundingText();
  void performEditorAction();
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

  @override
  void commitText(String text) => channel.invokeMethod<void>('commitText', text);

  @override
  void setComposingText(String text) => channel.invokeMethod<void>('setComposingText', text);

  @override
  void deleteSurroundingText() =>
      channel.invokeMethod<void>('deleteSurroundingText', {'before': 1, 'after': 0});

  @override
  void performEditorAction() => channel.invokeMethod<void>('performEditorAction');

  @override
  void moveCursor(int steps) =>
      channel.invokeMethod<void>('performEditorAction', {'cursorSteps': steps});

  @override
  void performHaptic() => channel.invokeMethod<void>('performHaptic');

  @override
  void requestSwitchIme() => channel.invokeMethod<void>('requestSwitchIme');

  @override
  void dismissKeyboard() => channel.invokeMethod<void>('dismissKeyboard');

  @override
  void openSettingsApp() => channel.invokeMethod<void>('openSettingsApp');

  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
  }) {
    channel.invokeMethod<void>('syncWindowGeometry', {
      'geometry': geometry.toJson(),
      'resizeEditing': resizeEditing,
      'sessionDockOverride': sessionDockOverride,
    });
  }

  @override
  void beginFloatingDrag() => channel.invokeMethod<void>('beginFloatingDrag');

  @override
  void endFloatingDrag({bool commit = true}) =>
      channel.invokeMethod<void>('endFloatingDrag', commit);

  Future<String?> getTextBeforeCursor(int length) =>
      channel.invokeMethod<String>('getTextBeforeCursor', length);

  void reportTelemetry(int latencyUs) =>
      channel.invokeMethod<void>('reportTelemetry', {'latency_us': latencyUs});
}
