import 'package:flutter/material.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../keyboard/boxime_keyboard_view.dart';
import '../keyboard/keyboard_controller.dart';
import 'simulator.dart';

void main() => runApp(const BoximeApp());

@pragma('vm:entry-point')
void imeMain(List<String> args) =>
    runApp(_ImeSurface(dataDir: args.isNotEmpty ? args.first : null));

class _ImeSurface extends StatefulWidget {
  final String? dataDir;
  const _ImeSurface({this.dataDir});
  @override
  State<_ImeSurface> createState() => _ImeState();
}

class _ImeState extends State<_ImeSurface> with WidgetsBindingObserver {
  late final KeyboardController controller;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    controller = KeyboardController(
      BoximeBridge.open(dataDir: widget.dataDir),
      ImeHostChannel(),
      dark: WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    );
    ImeHostChannel.channel.setMethodCallHandler((call) async {
      if (call.method == 'resetSession') controller.resetSession();
    });
  }

  @override
  void didChangePlatformBrightness() {
    controller.appearance(
      controller.style,
      WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    );
  }

  @override
  void dispose() {
    ImeHostChannel.channel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        color: Colors.transparent,
        debugShowCheckedModeBanner: false,
        home: BoximeKeyboardView(controller),
      );
}
