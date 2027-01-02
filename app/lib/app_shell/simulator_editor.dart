import 'package:flutter/material.dart';

import '../ime/ime_host_channel.dart';
import '../models/settings.dart';

class SimulatorEditor extends TextEditingController implements EditorHost, RevisableEditor {
  int? _candidateId;
  TextEditingValue? _candidateState;
  int _candidateLength = 0;
  Stopwatch? _space;
  int _spaceSequence = -1;

  @override
  void commitSpace(String text, int generation, String period) {
    final watch = _space;
    _space = null;
    if (text == ' ' && generation == _spaceSequence + 1 && watch != null && watch.elapsedMilliseconds <= 360 &&
        value == _candidateState && selection.end >= 2 &&
        RegExp(r'[a-zA-Z0-9㐀-鿿]').hasMatch(this.text[selection.end - 2])) {
      _candidateState = null;
      _replace(TextRange(start: selection.end - 1, end: selection.end), period);
      return;
    }
    commitText(text);
    _spaceSequence = generation;
    _space = Stopwatch()..start();
    _candidateState = value;
    _candidateId = null;
  }


  @override
  void commitCandidate(String text, int generation) {
    _space = null;
    commitText(text);
    _candidateId = generation;
    _candidateState = value;
    _candidateLength = text.length;
  }

  @override
  Future<bool> replaceCandidate(int generation, String replacement) async {
    if (_candidateId != generation || value != _candidateState) return false;
    _candidateId = null;
    _candidateState = null;
    _replace(TextRange(start: selection.end - _candidateLength, end: selection.end), replacement);
    return true;
  }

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

  final List<TextEditingValue> _undoStack = [];
  final List<TextEditingValue> _redoStack = [];
  String _localClipboard = '';

  void _recordUndoSnapshot() {
    if (_undoStack.isNotEmpty && _undoStack.last.text == value.text) return;
    _undoStack.add(value);
    if (_undoStack.length > 40) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _replace(TextRange range, String insert, {bool composing = false}) {
    if (!composing) _recordUndoSnapshot();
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

  @override
  void finishComposingText() => clearComposing();

  @override
  void performEditorAction() => commitText('\n');

  @override
  void performTextEditCommand(String command, {bool extendSelection = false}) {
    final cur = selection.isValid ? selection : TextSelection.collapsed(offset: text.length);
    switch (command) {
      case 'undo':
        if (_undoStack.isNotEmpty) {
          _redoStack.add(value);
          value = _undoStack.removeLast();
        }
      case 'redo':
        if (_redoStack.isNotEmpty) {
          _undoStack.add(value);
          value = _redoStack.removeLast();
        }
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
    bool handwritingFullScreen = false,
    double handwritingDockHeightDp = 152.0,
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
  Future<({bool deleted, bool hasMore})> deleteSurroundingTextWithStatus() async {
    final r = _range;
    if (!r.isCollapsed) {
      _replace(r, '');
      return (deleted: true, hasMore: _range.start > 0);
    }
    if (r.start == 0) {
      return (deleted: false, hasMore: false);
    }
    final previous = text.substring(0, r.start).characters.last;
    _replace(TextRange(start: r.start - previous.length, end: r.start), '');
    return (deleted: true, hasMore: _range.start > 0);
  }

  @override
  void clearAllText() {
    value = TextEditingValue.empty;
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
