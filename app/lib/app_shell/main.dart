import 'dart:async';

import 'package:flutter/material.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../keyboard/boxime_keyboard_view.dart';
import '../keyboard/keyboard_controller.dart';
import '../models/settings.dart';
import '../settings/clipboard_store.dart';
import '../settings/phrase_store.dart';
import '../settings/scheme_store.dart';
import '../settings/settings_store.dart';
import '../settings/sms_code_store.dart';
import 'simulator.dart';

void main() => runApp(const BoximeApp());

@pragma('vm:entry-point')
void imeMain(List<String> args) => runApp(
      _ImeSurface(
        dataDir: args.isNotEmpty ? args[0] : null,
        externalDir: args.length > 1 && args[1].isNotEmpty ? args[1] : null,
        nativeLibDir: args.length > 2 && args[2].isNotEmpty ? args[2] : null,
        activeLexiconPath: args.length > 3 && args[3].isNotEmpty ? args[3] : null,
        activeEmojiMapPath: args.length > 4 && args[4].isNotEmpty ? args[4] : null,
      ),
    );

class _ImeSurface extends StatefulWidget {
  final String? dataDir;
  final String? externalDir;
  final String? nativeLibDir;
  final String? activeLexiconPath;
  final String? activeEmojiMapPath;
  const _ImeSurface({
    this.dataDir,
    this.externalDir,
    this.nativeLibDir,
    this.activeLexiconPath,
    this.activeEmojiMapPath,
  });
  @override
  State<_ImeSurface> createState() => _ImeState();
}

class _ImeState extends State<_ImeSurface> with WidgetsBindingObserver {
  late final BoximeSettingsStore settingsStore;
  late final BoximeClipboardStore clipboardStore;
  late final BoximePhraseStore phraseStore;
  late final BoximeSmsCodeStore smsCodeStore;
  late final BoximeSchemeStore schemeStore;
  late final KeyboardController controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    settingsStore = BoximeSettingsStore();
    clipboardStore = BoximeClipboardStore();
    phraseStore = BoximePhraseStore();
    smsCodeStore = BoximeSmsCodeStore();
    schemeStore = BoximeSchemeStore();
    controller = KeyboardController(
      BoximeBridge.open(
        dataDir: widget.dataDir,
        externalDir: widget.externalDir,
        nativeLibDir: widget.nativeLibDir,
        lexiconPath: widget.activeLexiconPath,
        emojiMapPath: widget.activeEmojiMapPath,
      ),
      ImeHostChannel(),
      dark: WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
      settingsStore: settingsStore,
      clipboardStore: clipboardStore,
      phraseStore: phraseStore,
      smsCodeStore: smsCodeStore,
    );
    schemeStore.onSchemeReloaded = (lexPath, emojiPath) {
      if (!mounted) return;
      controller.reloadLexicon(
        lexiconPath: lexPath.isEmpty ? null : lexPath,
        emojiMapPath: emojiPath.isEmpty ? null : emojiPath,
      );
    };
    controller.onReloadEngineRequested = () {
      unawaited(
        schemeStore.ensureDeployedIfNeeded(force: true).then((compiled) {
          if (!compiled) unawaited(schemeStore.reloadEngine());
        }),
      );
    };
    unawaited(schemeStore.ensureDeployedIfNeeded());
    unawaited(settingsStore.initialize());
    unawaited(clipboardStore.initialize());
    unawaited(phraseStore.initialize());
    unawaited(smsCodeStore.initialize());
    // Log asynchronous NPU / BoximeLM loader completion once ready (or on error) for diagnostics.
    Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || timer.tick > 15) {
        timer.cancel();
        return;
      }
      final st = controller.bridge.aiStatus();
      final state = st['state']?.toString() ?? 'idle';
      if (state != 'loading') {
        debugPrint(
          'BoximeNWP status: state=$state backend=${st['backend']} static_lm=${st['has_static_lm']}',
        );
        timer.cancel();
      }
    });
    ImeHostChannel.channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'inputViewStarted':
          final args = call.arguments;
          if (args is! Map) return null;
          (controller.editor as ImeHostChannel).session = args['session'] as int;
          controller.onInputViewStarted(
            password: args['password'] == true,
            noLearning: args['noLearning'] == true,
            incognito: args['incognito'] == true,
            layout: args['layout'] as String? ?? 'text',
            decimal: args['decimal'] == true,
            signed: args['signed'] == true,
            reset: args['reset'] != false,
          );
        case 'personalWords':
          return controller.personalWords(Map<String, dynamic>.from(call.arguments as Map));
        case 'resetLearning':
          return controller.bridge is NativeBoximeBridge && controller.resetUserLearning();
        case 'applyModels':
          final bridge = controller.bridge;
          final disk = call.arguments as Map;
          final lib = widget.nativeLibDir;
          return bridge is NativeBoximeBridge && bridge.replaceModels(
            disk['nwpInstalled'] == true ? disk['nwpDir'] as String? : null,
            disk['lmPath'] as String?,
            lib == null ? 'libonnxruntime.so' : '$lib/libonnxruntime.so',
          );
        case 'aiStatus':
          return controller.bridge.aiStatus();
        case 'resetSession':
          final args = call.arguments;
          final leftCtx = args is Map ? args['leftContext']?.toString() : null;
          controller.resetSession(leftContext: leftCtx);
        case 'sessionHidden':
          controller.onSessionHidden();
        case 'setLeftContext':
          if (call.arguments is String) {
            controller.setLeftContext(call.arguments as String);
            controller.syncWindowState();
          }
        case 'cursorContextChanged':
          if (call.arguments is String) {
            controller.onCursorContextChanged(call.arguments as String);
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
    schemeStore.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        color: Colors.transparent,
        debugShowCheckedModeBanner: false,
        home: BoximeKeyboardView(controller),
      );
}
