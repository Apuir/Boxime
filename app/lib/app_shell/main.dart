import 'dart:async';

import 'package:flutter/material.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../keyboard/boxime_keyboard_view.dart';
import '../keyboard/keyboard_controller.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/phrase_store.dart';
import '../settings/settings_store.dart';
import '../settings/sms_code_store.dart';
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
  late final BoximeSettingsStore settingsStore;
  late final BoximeClipboardStore clipboardStore;
  late final BoximePhraseStore phraseStore;
  late final BoximeSmsCodeStore smsCodeStore;
  late final KeyboardController controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    settingsStore = BoximeSettingsStore();
    clipboardStore = BoximeClipboardStore();
    phraseStore = BoximePhraseStore();
    smsCodeStore = BoximeSmsCodeStore();
    controller = KeyboardController(
      BoximeBridge.open(dataDir: widget.dataDir),
      ImeHostChannel(),
      dark: WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
      settingsStore: settingsStore,
      clipboardStore: clipboardStore,
      phraseStore: phraseStore,
      smsCodeStore: smsCodeStore,
    );
    unawaited(settingsStore.initialize());
    unawaited(clipboardStore.initialize());
    unawaited(phraseStore.initialize());
    unawaited(smsCodeStore.initialize());
    ImeHostChannel.channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'resetSession':
          final args = call.arguments;
          final leftCtx = args is Map ? args['leftContext']?.toString() : null;
          controller.resetSession(leftContext: leftCtx);
        case 'setLeftContext':
          if (call.arguments is String) {
            controller.setLeftContext(call.arguments as String);
          }
        case 'externalCursorMoved':
          controller.onExternalCursorMoved();
        case 'hostMetrics':
          if (call.arguments is Map) {
            controller.updateHostMetrics(
              HostDisplayMetrics.fromMap(call.arguments as Map<Object?, Object?>),
            );
          }
        case 'floatingPositionCommitted':
          if (call.arguments is Map) {
            final map = call.arguments as Map<Object?, Object?>;
            final x = (map['xFraction'] as num?)?.toDouble();
            final y = (map['yFraction'] as num?)?.toDouble();
            final landscape = map['isLandscape'] as bool?;
            if (x != null && y != null) {
              controller.commitFloatingPosition(x, y, isLandscapeOverride: landscape);
            }
          }
      }
    });
  }

  @override
  void didChangePlatformBrightness() {
    controller.setPlatformBrightness(
      WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    );
  }

  @override
  void dispose() {
    ImeHostChannel.channel.setMethodCallHandler(null);
    WidgetsBinding.instance.removeObserver(this);
    controller.dispose();
    settingsStore.dispose();
    clipboardStore.dispose();
    phraseStore.dispose();
    smsCodeStore.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        color: Colors.transparent,
        debugShowCheckedModeBanner: false,
        home: BoximeKeyboardView(controller),
      );
}
