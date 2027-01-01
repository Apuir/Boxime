import 'dart:io';
import 'package:boxime_app/app_shell/simulator_editor.dart';
import 'package:boxime_app/ffi/boxime_ffi.dart';
import 'package:boxime_app/keyboard/keyboard_controller.dart';
import 'package:boxime_app/models/settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'local conversion requires selection, preserves original and resets on field changes',
    (tester) async {
      final bridge =
          BoximeBridge.open(userDbPath: ':memory:') as NativeBoximeBridge;
      final host = SimulatorEditor(() {});
      final c = KeyboardController(bridge, host);
      expect(bridge.convert('date', DateTime(2025, 1, 1)).first, '2025-01-01');
      for (final pair in {
        '123*456': '56088',
        '100mm': '10cm',
        '1234.56': '壹仟贰佰叁拾肆元伍角陆分',
      }.entries) {
        c.executeTool(BoximeToolId.convert);
        for (final ch in pair.key.split('')) {
          c.input({'kind': 'commit_text', 'text': ch});
        }
        expect(c.conversions.first, pair.value);
        expect(c.conversions.last, pair.key);
        expect(host.text, isEmpty);
        c.finishConversion();
      }
      c.executeTool(BoximeToolId.convert);
      c.input({'kind': 'commit_text', 'text': '123*456'});
      c.finishConversion(c.conversions.first);
      expect(host.text, '56088');
      c.executeTool(BoximeToolId.convert);
      c.onInputViewStarted(password: true);
      expect(c.converting, isFalse);
      expect(c.conversions, isEmpty);
      c.dispose();
      host.dispose();
    },
    skip: !Platform.isLinux,
  );
}
