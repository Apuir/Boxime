import 'dart:io';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('broken dictionary preserves real reset and live repair', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('boxime-repair-');
    final broken = File('${dir.path}/broken.bxlex')..writeAsStringSync('bad');
    final bridge =
        BoximeBridge.open(
              lexiconPath: broken.path,
              userDbPath: '${dir.path}/user.db',
            )
            as NativeBoximeBridge;
    final editor = SimulatorEditor(() {});
    final c = KeyboardController(bridge, editor);
    addTearDown(() {
      c.dispose();
      editor.dispose();
      dir.deleteSync(recursive: true);
    });
    expect(bridge.lexiconReady, isFalse);
    c.selectChineseSlot(KeyboardKind.qwerty);
    c.onInputViewStarted(password: false);
    c.resetSession();
    expect(c.statusNotice, contains('直接输入'));
    c.input({'kind': 'char', 'ch': 'a'});
    expect(editor.text, 'a');
    expect(c.snapshot.rawInput, isEmpty);
    expect(bridge.resetLearning(), isTrue);
    File('${dir.path}/test.dict.yaml').writeAsStringSync(
      '---\nname: test\nversion: "1"\n...\n你好\tni hao\t9999\n',
    );
    final valid = '${dir.path}/ok.bxlex';
    expect(bridge.compileLexiconDir(dir.path, valid)['ok'], isTrue);
    c.reloadLexicon(lexiconPath: valid);
    expect(bridge.lexiconReady, isTrue);
    expect(c.english, isFalse);
    for (final ch in 'nihao'.split('')) {
      c.input({'kind': 'char', 'ch': ch});
    }
    expect(c.snapshot.candidates.first.text, '你好');
    await tester.pump(const Duration(seconds: 3));
  }, skip: !Platform.isLinux);
}
