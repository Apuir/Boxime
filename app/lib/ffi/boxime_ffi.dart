import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:ffi/ffi.dart';

import '../models/engine.dart';
import '../models/layout.dart';
import 'layout_fixtures.g.dart' as fixtures;

part 'mock_boxime_bridge.dart';

const dynamicSeed = 0xff567bce;
final _pairs = (jsonDecode(fixtures.pairs) as Json).cast<String,String>();

KeyAction symbolAction(String text) {
  final close = _pairs[text];
  return close == null ? KeyAction.input('commit_text',{'text':text}) :
    KeyAction.input('commit_pair',{'open':text,'close':close});
}

abstract interface class BoximeBridge {
  static String? _findFile(List<String> candidates) {
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  static String? _findDir(List<String> candidates) {
    for (final path in candidates) {
      if (Directory(path).existsSync()) return path;
    }
    return null;
  }

  factory BoximeBridge.open({
    String? dataDir,
    String? externalDir,
    String? nativeLibDir,
    String? lexiconPath,
    String? emojiMapPath,
    String? lmPath,
    String? userDbPath,
    String? nwpModelDir,
  }) {
    final androidDir = Platform.isAndroid
        ? _findDir([
            if (dataDir != null && dataDir.isNotEmpty) dataDir,
            '/data/user/0/com.boxime.ime/files',
            '/data/data/com.boxime.ime/files',
          ])
        : null;
    final androidExtDir = Platform.isAndroid
        ? _findDir([
            if (externalDir != null && externalDir.isNotEmpty) externalDir,
            '/storage/emulated/0/Android/data/com.boxime.ime/files',
            '/sdcard/Android/data/com.boxime.ime/files',
          ])
        : null;
    String? managed;
    if (androidDir != null) {
      final root = '$androidDir/model/managed';
      try {
        final id = File('$root/active').readAsLinesSync().firstOrNull;
        if (id != null && RegExp(r'^slot-[a-f0-9-]{36}$').hasMatch(id)) {
          managed = '$root/$id';
        }
      } on FileSystemException {
        // Existing installations may only have the legacy external folders.
      }
    }
    final resolvedLexicon = lexiconPath ??
        (Platform.isLinux
            ? _findFile(['../bench/work/wanxiang.bxlex', 'bench/work/wanxiang.bxlex'])
            : _findFile([
                if (androidExtDir != null) '$androidExtDir/rime/build/default.bxlex',
                if (androidDir != null) '$androidDir/wanxiang.bxlex',
              ]));
    final resolvedLm = lmPath ??
        (Platform.isLinux
            ? _findFile(['../bench/work/boxime.bxlm', 'bench/work/boxime.bxlm'])
            : _findFile([
                if (managed != null) '$managed/daily.bxlm',
                if (androidExtDir != null) '$androidExtDir/model/ctx/daily.bxlm',
                if (androidExtDir != null) '$androidExtDir/model/nwp/daily.bxlm',
                if (androidExtDir != null) '$androidExtDir/daily.bxlm',
                if (androidDir != null) '$androidDir/model/ctx/daily.bxlm',
                if (androidDir != null) '$androidDir/model/nwp/daily.bxlm',
                if (androidDir != null) '$androidDir/daily.bxlm',
                if (androidDir != null) '$androidDir/boxime.bxlm',
              ]));
    final resolvedUserDb = userDbPath ?? (androidDir != null ? '$androidDir/user_lm.db' : null);
    final resolvedNwpDir = nwpModelDir ??
        _findDir([
          if (managed != null && File('$managed/manifest.json').existsSync()) managed,
          if (androidExtDir != null && File('$androidExtDir/model/ctx/manifest.json').existsSync())
            '$androidExtDir/model/ctx',
          if (androidDir != null && File('$androidDir/model/ctx/manifest.json').existsSync())
            '$androidDir/model/ctx',
          if (androidExtDir != null && File('$androidExtDir/model/nwp/manifest.json').existsSync())
            '$androidExtDir/model/nwp',
          if (androidDir != null && File('$androidDir/model/nwp/manifest.json').existsSync())
            '$androidDir/model/nwp',
        ]);
    final resolvedOrtLib = Platform.isAndroid
        ? _findFile([
            if (nativeLibDir != null && nativeLibDir.isNotEmpty) '$nativeLibDir/libonnxruntime.so',
          ]) ??
            'libonnxruntime.so'
        : _findFile(['/usr/lib/libonnxruntime.so']);
    for (final path in [
      if (Platform.isAndroid) 'libboxime_ffi.so',
      if (Platform.isLinux)
        for (final profile in ['release', 'debug']) '../rust/target/$profile/libboxime_ffi.so',
      if (Platform.isLinux)
        for (final profile in ['release', 'debug']) 'rust/target/$profile/libboxime_ffi.so',
    ]) {
      if (Platform.isLinux && !File(path).existsSync()) continue;
      try {
        final lib = DynamicLibrary.open(path);
        NativeBoximeBridge bridge;
        try {
          bridge = NativeBoximeBridge(lib,
            lexiconPath: resolvedLexicon,
            lmPath: Platform.isAndroid ? null : resolvedLm,
            userDbPath: resolvedUserDb,
          );
        } on StateError {
          // A damaged optional file must not disconnect the live personal DB
          // or prevent the scheme manager from deploying a repaired lexicon.
          bridge = NativeBoximeBridge(lib, userDbPath: resolvedUserDb);
          if (resolvedLexicon != null) {
            bridge.reloadLexicon(lexiconPath: resolvedLexicon);
          }
        }
        if (emojiMapPath != null &&
            emojiMapPath.isNotEmpty &&
            FileSystemEntity.typeSync(emojiMapPath) != FileSystemEntityType.notFound) {
          bridge.reloadLexicon(emojiMapPath: emojiMapPath);
        }
        if (Platform.isAndroid && (resolvedNwpDir != null || resolvedLm != null)) {
          bridge.replaceModels(resolvedNwpDir, resolvedLm, resolvedOrtLib);
        } else if (resolvedNwpDir != null) {
          bridge.attachAi(resolvedNwpDir, ortLibPath: resolvedOrtLib);
        }
        return bridge;
      } on ArgumentError {
        // A development build may have the cdylib but no exported ABI yet.
      } on StateError {
        // Engine resources may not be installed.
      }
    }
    return LiteralBoximeBridge();
  }

  EngineSnapshot setMode(Json mode);
  EngineSnapshot handleInput(Json input);
  EngineSnapshot? pollAi();
  bool resetLearning();
  bool updateConfig(Json configPatch);
  bool reloadLexicon({String? lexiconPath, String? emojiMapPath});
  Json compileLexiconDir(String sourceDir, String outBxlexPath);
  Json compileLexiconSchema(String sourceDir, String? schemaId, String outBxlexPath);
  bool attachAi(String modelDir, {String? ortLibPath});
  Json aiStatus();
  KeyboardSpec layout(KeyboardKind kind,LayoutPreferences prefs,{bool halfWidth=false});
  ThemePalette palette(ThemeStyle style,bool dark,{int seed=dynamicSeed});
  KeyBubbleGeometry bubble(Rect key,double width,int count,{double cornerRadius=0});
  bool isSwipeUp(double dx,double dy,double height,{double ratio=1,double directionTan=1.5,double slop=8});
  void dispose();
}

typedef _StringPtr = Pointer<Utf8>;
typedef _Handle = Pointer<Void>;
typedef _Create = _Handle Function(_StringPtr,_StringPtr,_StringPtr,_StringPtr,_StringPtr,_StringPtr);
typedef _Layout = _StringPtr Function(_StringPtr,_StringPtr,_StringPtr);
typedef _Input = _StringPtr Function(_Handle,_StringPtr);

class NativeBoximeBridge implements BoximeBridge {
  final DynamicLibrary _lib;
  late final _reselect = _lib.lookupFunction<_Input, _Input>('boxime_engine_reselect');
  Json? reselect(int generation, {int? index, String? replacement}) =>
      using((a) => _read(_reselect(_handle, _json(a, {
        'generation': generation,
        if (index != null) 'index': index,
        if (replacement != null) 'replacement': replacement,
      }))));

  late final _create=_lib.lookupFunction<_Create,_Create>('boxime_engine_create');
  late final _destroy=_lib.lookupFunction<Void Function(_Handle),void Function(_Handle)>('boxime_engine_destroy');
  late final _setMode=_lib.lookupFunction<_Input,_Input>('boxime_engine_set_mode');
  late final _handleInput=_lib.lookupFunction<_Input,_Input>('boxime_engine_handle_input');
  late final _poll=_lib.lookupFunction<_StringPtr Function(_Handle),_StringPtr Function(_Handle)>('boxime_engine_poll_ai');
  late final _validateShuangpin = _lib.lookupFunction<
      Bool Function(_StringPtr), bool Function(_StringPtr)>('boxime_shuangpin_validate');

  bool validateShuangpin(String scheme) => !scheme.contains('\u0000') &&
      using((a) => _validateShuangpin(scheme.toNativeUtf8(allocator: a)));

  late final _convert = _lib.lookupFunction<_StringPtr Function(_StringPtr), _StringPtr Function(_StringPtr)>('boxime_convert');

  List<String> convert(String raw, DateTime now) => using((a) {
    final result = _read(_convert(_json(a, {
      'raw': raw,
      'local': [now.year, now.month, now.day, now.hour, now.minute, now.second],
    })));
    return (result?['values'] as List?)?.cast<String>() ?? const [];
  });
  late final _words=_lib.lookupFunction<_Input,_Input>('boxime_engine_words');
  Json manageWords(Json cmd) => using((a) =>
      _read(_words(_handle, _json(a, cmd))) ?? (throw StateError('个人词库不可用')));
  late final _reset=_lib.lookupFunction<Bool Function(_Handle),bool Function(_Handle)>('boxime_engine_reset_learning');
  late final _updateConfig=_lib.lookupFunction<Bool Function(_Handle,_StringPtr),bool Function(_Handle,_StringPtr)>('boxime_engine_update_config');
  late final _reloadLexicon=_lib.lookupFunction<Bool Function(_Handle,_StringPtr,_StringPtr),bool Function(_Handle,_StringPtr,_StringPtr)>('boxime_engine_reload_lexicon');
  late final _compileLexicon=_lib.lookupFunction<_StringPtr Function(_StringPtr,_StringPtr),_StringPtr Function(_StringPtr,_StringPtr)>('boxime_lexicon_compile_dir');
  late final _compileLexiconSchema=_lib.lookupFunction<_StringPtr Function(_StringPtr,_StringPtr,_StringPtr),_StringPtr Function(_StringPtr,_StringPtr,_StringPtr)>('boxime_lexicon_compile_schema');
  late final _attachAi=_lib.lookupFunction<Bool Function(_Handle,_StringPtr,_StringPtr),bool Function(_Handle,_StringPtr,_StringPtr)>('boxime_engine_attach_ai');
  late final _aiStatus=_lib.lookupFunction<_StringPtr Function(_Handle),_StringPtr Function(_Handle)>('boxime_engine_ai_status');
  late final _layout=_lib.lookupFunction<_Layout,_Layout>('boxime_layout_build');
  late final _theme=_lib.lookupFunction<_StringPtr Function(_StringPtr,Bool,Uint32),_StringPtr Function(_StringPtr,bool,int)>('boxime_theme_palette');
  late final _bubble=_lib.lookupFunction<_StringPtr Function(Int32,Float,Float,Float,Float,Float,Uint32,Float,Float,Float),
    _StringPtr Function(int,double,double,double,double,double,int,double,double,double)>('boxime_bubble_geometry');
  late final _swipe=_lib.lookupFunction<Bool Function(Float,Float,Float,Float,Float,Float),
    bool Function(double,double,double,double,double,double)>('boxime_is_swipe_up');
  late final _free=_lib.lookupFunction<Void Function(_StringPtr),void Function(_StringPtr)>('boxime_string_free');

  late _Handle _handle;
  bool lexiconReady = false;
  NativeBoximeBridge(this._lib,{Json? config,String? lexiconPath,String? lmPath,
      String? userDbPath,String? rimeSharedDir,String? rimeUserDir}) {
    // Resolve every symbol before taking ownership of a handle.
    [_destroy,_replaceModels,_words,_reselect,_convert,_validateShuangpin,_setMode,_handleInput,_poll,_reset,_updateConfig,_reloadLexicon,_compileLexicon,_compileLexiconSchema,_attachAi,_aiStatus,_layout,_theme,_bubble,_swipe,_free];
    _handle = using((arena){
      _StringPtr path(String? value)=>value?.toNativeUtf8(allocator:arena)??nullptr;
      return _create(path(config==null?null:jsonEncode(config)), path(lexiconPath),path(lmPath),
        path(userDbPath),path(rimeSharedDir),path(rimeUserDir));
    });
    if(_handle==nullptr) throw StateError('Boxime engine initialization failed');
    lexiconReady = lexiconPath?.isNotEmpty == true;
  }

  _StringPtr _json(Arena arena,Object value)=>jsonEncode(value).toNativeUtf8(allocator:arena);

  Json? _read(_StringPtr ptr, {bool status = false}){
    if(ptr==nullptr) return null;
    try {
      final result=jsonDecode(ptr.toDartString()) as Json?;
      if(!status && result?['error']!=null) throw StateError(result!['error'].toString());
      return result;
    } finally {
      _free(ptr);
    }
  }

  @override
  EngineSnapshot setMode(Json mode)=>using((a)=>EngineSnapshot.fromJson(_read(_setMode(_handle,_json(a,mode)))!));
  @override
  EngineSnapshot handleInput(Json input)=>using((a)=>
    EngineSnapshot.fromJson(_read(_handleInput(_handle,_json(a,input)))!));
  @override
  EngineSnapshot? pollAi(){
    final result=_read(_poll(_handle));
    return result==null?null:EngineSnapshot.fromJson(result);
  }
  @override
  bool resetLearning()=>_reset(_handle);
  @override
  bool updateConfig(Json configPatch)=>using((a)=>_updateConfig(_handle,_json(a,configPatch)));
  @override
  bool reloadLexicon({String? lexiconPath, String? emojiMapPath}) {
    final ok = using((a) => _reloadLexicon(
        _handle,
        lexiconPath == null || lexiconPath.isEmpty ? nullptr : lexiconPath.toNativeUtf8(allocator: a),
        emojiMapPath == null || emojiMapPath.isEmpty ? nullptr : emojiMapPath.toNativeUtf8(allocator: a),
      ));
    if (ok && lexiconPath?.isNotEmpty == true) lexiconReady = true;
    return ok;
  }
  @override
  Json compileLexiconDir(String sourceDir, String outBxlexPath) => using((a) =>
      _read(_compileLexicon(
        sourceDir.toNativeUtf8(allocator: a),
        outBxlexPath.toNativeUtf8(allocator: a),
      )) ??
      const {'ok': false, 'error': 'compile returned null'});

  @override
  Json compileLexiconSchema(String sourceDir, String? schemaId, String outBxlexPath) =>
      using((a) =>
          _read(_compileLexiconSchema(
            sourceDir.toNativeUtf8(allocator: a),
            schemaId == null || schemaId.isEmpty ? nullptr : schemaId.toNativeUtf8(allocator: a),
            outBxlexPath.toNativeUtf8(allocator: a),
          )) ??
          const {'ok': false, 'error': 'compile returned null'});

  /// Compiles a Rime directory (optionally following `<schemaId>.schema.yaml`)
  /// on a background isolate so large dictionaries never block the UI thread.
  static Future<Json> compileLexiconDirAsync(
    String sourceDir,
    String outBxlexPath, {
    String? schemaId,
  }) {
    return Isolate.run(() {
      final libPath = Platform.isAndroid
          ? 'libboxime_ffi.so'
          : (File('../rust/target/release/libboxime_ffi.so').existsSync()
              ? '../rust/target/release/libboxime_ffi.so'
              : 'rust/target/release/libboxime_ffi.so');
      try {
        final lib = DynamicLibrary.open(libPath);
        final compile = lib.lookupFunction<
            _StringPtr Function(_StringPtr, _StringPtr, _StringPtr),
            _StringPtr Function(_StringPtr, _StringPtr, _StringPtr)>('boxime_lexicon_compile_schema');
        final free = lib.lookupFunction<Void Function(_StringPtr), void Function(_StringPtr)>(
          'boxime_string_free',
        );
        return using((arena) {
          final ptr = compile(
            sourceDir.toNativeUtf8(allocator: arena),
            schemaId == null || schemaId.isEmpty
                ? nullptr
                : schemaId.toNativeUtf8(allocator: arena),
            outBxlexPath.toNativeUtf8(allocator: arena),
          );
          if (ptr == nullptr) return <String, Object?>{'ok': false, 'error': '编译失败'};
          try {
            return (jsonDecode(ptr.toDartString()) as Map).cast<String, Object?>();
          } finally {
            free(ptr);
          }
        });
      } catch (e) {
        return <String, Object?>{'ok': false, 'error': e.toString()};
      }
    });
  }
  @override
  bool attachAi(String modelDir, {String? ortLibPath}) => using((a) => _attachAi(
        _handle,
        modelDir.toNativeUtf8(allocator: a),
        ortLibPath == null ? nullptr : ortLibPath.toNativeUtf8(allocator: a),
      ));
  late final _replaceModels = _lib.lookupFunction<
      Bool Function(_Handle, _StringPtr, _StringPtr, _StringPtr),
      bool Function(_Handle, _StringPtr, _StringPtr, _StringPtr)>('boxime_engine_replace_models');

  bool replaceModels(String? model, String? lm, String? ort) => using((a) {
    _StringPtr path(String? path) => path == null ? nullptr : path.toNativeUtf8(allocator: a);
    return _replaceModels(_handle, path(model), path(lm), path(ort));
  });

  @override
  Json aiStatus() => _read(_aiStatus(_handle), status: true) ?? const {'state': 'error'};
  @override
  KeyboardSpec layout(KeyboardKind kind,LayoutPreferences prefs,{bool halfWidth=false})=>using((a)=>
    KeyboardSpec.fromJson(_read(_layout(_json(a,kind.name),_json(a,prefs),
      _json(a,halfWidth?'half_width':'full_width')))!));
  @override
  ThemePalette palette(ThemeStyle style,bool dark,{int seed=dynamicSeed})=>using((a)=>
    ThemePalette.fromJson(_read(_theme(_json(a,style.wire),dark,seed))!));
  @override
  KeyBubbleGeometry bubble(Rect key,double width,int count,{double cornerRadius=0})=>
    // Flutter positions and canvas coordinates are already logical pixels.
    KeyBubbleGeometry.fromJson(_read(_bubble(width.round(),key.left,key.top,key.right,key.bottom,42,count,48,6,cornerRadius))!);
  @override
  bool isSwipeUp(double dx,double dy,double height,{double ratio=1,double directionTan=1.5,double slop=8})=>
    _swipe(dx,dy,height,ratio,directionTan,slop);
  @override
  void dispose(){
    if(_handle!=nullptr) _destroy(_handle);
    _handle=nullptr;
  }
}

String? literalInput(Json key) => switch (key['kind']) {
  'char' => key['ch'] as String,
  't9_digit' => key['digit'].toString(),
  'space' => ' ',
  'segment' => "'",
  'commit_text' => key['text'] as String,
  'commit_pair' => key['open'] as String,
  _ => null,
};

/// Only static key geometry is shared with previews. No simulated vocabulary.
class LiteralBoximeBridge with _StaticLayout implements BoximeBridge {
  int _generation = 0;
  Json _mode = const {'type': 'english'};
  @override
  EngineSnapshot setMode(Json mode) {
    _mode = mode;
    return handleInput(const {'kind': 'clear'});
  }
  @override
  EngineSnapshot handleInput(Json input) => EngineSnapshot(
    generation: ++_generation, mode: _mode, backendTag: 'unavailable',
    committedText: literalInput(input),
  );
  @override
  EngineSnapshot? pollAi() => null;
  @override
  bool resetLearning() => false;
  @override
  bool updateConfig(Json configPatch) => false;
  @override
  bool reloadLexicon({String? lexiconPath, String? emojiMapPath}) => false;
  @override
  Json compileLexiconDir(String sourceDir, String outBxlexPath) =>
      const {'ok': false, 'error': '输入引擎不可用'};
  @override
  Json compileLexiconSchema(String sourceDir, String? schemaId, String outBxlexPath) =>
      compileLexiconDir(sourceDir, outBxlexPath);
  @override
  bool attachAi(String modelDir, {String? ortLibPath}) => false;
  @override
  Json aiStatus() => const {'state': 'error', 'error': '输入引擎不可用'};
  @override
  void dispose() {}
}
