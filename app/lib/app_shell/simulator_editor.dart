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
  void commitSmsCode(String code) => commitText(code);

  @override
  void setComposingText(String text) => _replace(_range, text, composing: true);

  String _localClipboard = '';

  @override
  void performEditorAction() => commitText('\n');

  @override
  void performTextEditCommand(String command, {bool extendSelection = false}) {
    final cur = selection.isValid ? selection : TextSelection.collapsed(offset: text.length);
    switch (command) {
      case 'selectAll':
        selection = TextSelection(baseOffset: 0, extentOffset: text.length);
      case 'copy':
        if (!cur.isCollapsed) _localClipboard = cur.textInside(text);
      case 'cut':
        if (!cur.isCollapsed) {
          _localClipboard = cur.textInside(text);
          _replace(TextRange(start: cur.start, end: cur.end), '');
        }
      case 'paste':
        if (_localClipboard.isNotEmpty) commitText(_localClipboard);
      case 'moveHome':
        selection = extendSelection
            ? TextSelection(baseOffset: cur.baseOffset, extentOffset: 0)
            : const TextSelection.collapsed(offset: 0);
      case 'moveEnd':
        selection = extendSelection
            ? TextSelection(baseOffset: cur.baseOffset, extentOffset: text.length)
            : TextSelection.collapsed(offset: text.length);
      case 'left':
      case 'up':
        final extent = cur.extentOffset;
        final next = extent == 0
            ? 0
            : extent - text.substring(0, extent).characters.last.length;
        selection = extendSelection
            ? TextSelection(baseOffset: cur.baseOffset, extentOffset: next)
            : TextSelection.collapsed(offset: next);
      case 'right':
      case 'down':
        final extent = cur.extentOffset;
        final next = extent >= text.length
            ? text.length
            : extent + text.substring(extent).characters.first.length;
        selection = extendSelection
            ? TextSelection(baseOffset: cur.baseOffset, extentOffset: next)
            : TextSelection.collapsed(offset: next);
    }
  }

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
