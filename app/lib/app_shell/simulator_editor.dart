import 'package:flutter/material.dart';

import '../ime/ime_host_channel.dart';
import '../models/settings.dart';

class SimulatorEditor extends TextEditingController implements EditorHost {
  final VoidCallback switchIme;
  final VoidCallback? onDismiss;
  final VoidCallback? onOpenSettings;

  SimulatorEditor(
    this.switchIme, {
    this.onDismiss,
    this.onOpenSettings,
  });

  TextRange get _range => value.composing.isValid
      ? value.composing
      : selection.isValid
          ? selection
          : TextRange.collapsed(text.length);

  void _replace(TextRange range, String insert, {bool composing = false}) {
    final end = range.start + insert.length;
    value = TextEditingValue(
      text: text.replaceRange(range.start, range.end, insert),
      selection: TextSelection.collapsed(offset: end),
      composing: composing && insert.isNotEmpty ? TextRange(start: range.start, end: end) : TextRange.empty,
    );
  }

  @override
  void commitText(String text) => _replace(_range, text);

  @override
  void setComposingText(String text) => _replace(_range, text, composing: true);

  @override
  void performEditorAction() => commitText('\n');

  @override
  void performHaptic() {}

  @override
  void requestSwitchIme() => switchIme();

  @override
  void dismissKeyboard() => onDismiss?.call();

  @override
  void openSettingsApp() => onOpenSettings?.call();

  @override
  void syncWindowGeometry({
    required OrientationGeometry geometry,
    required bool resizeEditing,
    required bool sessionDockOverride,
  }) {}

  @override
  void beginFloatingDrag() {}

  @override
  void endFloatingDrag({bool commit = true}) {}

  @override
  void deleteSurroundingText() {
    final r = _range;
    if (!r.isCollapsed) {
      _replace(r, '');
      return;
    }
    if (r.start == 0) return;
    final previous = text.substring(0, r.start).characters.last;
    _replace(TextRange(start: r.start - previous.length, end: r.start), '');
  }

  @override
  void moveCursor(int steps) {
    final offset = _range.end;
    final next = steps < 0
        ? offset - text.substring(0, offset).characters.takeLast(-steps).string.length
        : offset + text.substring(offset).characters.take(steps).string.length;
    selection = TextSelection.collapsed(offset: next);
  }
}
