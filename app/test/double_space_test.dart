import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('double space is opt in, local and disabled in private fields', (
    t,
  ) async {
    final editor = SimulatorEditor(() {});
    final c = KeyboardController(MockBoximeBridge(), editor);
    addTearDown(() {
      c.dispose();
      editor.dispose();
    });
    void twoSpaces() {
      for (var i = 0; i < 2; i++) {
        c.input({'kind': 'space'});
      }
    }

    expect(GestureSettings.fromJson({}).doubleSpacePeriod, isFalse);
    final value = c.settings.gesture.copyWith(doubleSpacePeriod: true);
    expect(GestureSettings.fromJson(value.toJson()), value);
    c.settingsStore.update((s) => s.copyWith(gesture: value));
    editor.commitText('好');
    c.input({'kind': 'space'});
    c.onCursorContextChanged(editor.text);
    c.input({'kind': 'space'});
    expect(editor.text, '好。');
    c.selectEnglishSlot();
    editor.commitText('Hi');
    twoSpaces();
    expect(editor.text, '好。Hi. ');
    c.onInputViewStarted(password: true);
    editor.commitText('x');
    twoSpaces();
    expect(editor.text, '好。Hi. x  ');
    c.onInputViewStarted(password: false, noLearning: true);
    editor.commitText('私');
    twoSpaces();
    expect(editor.text.endsWith('私  '), isTrue);
    c.onInputViewStarted(password: false);
    editor.commitText('好！');
    twoSpaces();
    expect(editor.text.endsWith('好！  '), isTrue);
    editor.commitText('好');
    c.input({'kind': 'space'});
    c.onInputViewStarted(password: false);
    c.input({'kind': 'space'});
    expect(editor.text.endsWith('好  '), isTrue);
    await t.pump(const Duration(seconds: 1));
  });
}
