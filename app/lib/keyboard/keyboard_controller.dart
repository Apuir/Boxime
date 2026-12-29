import 'dart:async';

import 'package:flutter/widgets.dart';

import '../ffi/boxime_ffi.dart';
import '../ime/ime_host_channel.dart';
import '../models/engine.dart';
import '../models/layout.dart';

class KeyboardController extends ChangeNotifier {
  final BoximeBridge bridge;
  final EditorHost editor;
  KeyboardController(this.bridge,this.editor,{this.dark=false}) {
    palette=bridge.palette(style,dark);
    _loadLayout();
    snapshot=bridge.setMode(_mode);
  }

  KeyboardKind kind=KeyboardKind.t9;
  KeyboardKind _chinese=KeyboardKind.t9;
  bool english=false,shift=false,expanded=false;
  int category=1;
  final recent=<String>[];
  LayoutPreferences preferences=const LayoutPreferences();
  ThemeStyle style=ThemeStyle.craft;
  bool dark;
  late ThemePalette palette;
  late KeyboardSpec spec;
  EngineSnapshot snapshot=const EngineSnapshot();
  int fastUs=0;
  Timer? _poll;
  Json get _mode=>{'type':english?'english':_chinese==KeyboardKind.t9?'pinyin_t9':'pinyin_qwerty'};
  KeyboardKind get _base=>english?KeyboardKind.qwerty:_chinese;
  bool get isPreview=>bridge is MockBoximeBridge;

  void _loadLayout(){
    spec=bridge.layout(kind,preferences,halfWidth:english);
  }
  void appearance(ThemeStyle value,bool night){
    style=value;
    dark=night;
    palette=bridge.palette(style,dark);
    notifyListeners();
  }
  void customize(LayoutPreferences prefs){
    preferences=prefs;
    _loadLayout();
    notifyListeners();
  }
  void switchLayout(KeyboardKind next,{bool preserveLanguage=false}){
    if(next==KeyboardKind.t9||next==KeyboardKind.qwerty){
      if(!preserveLanguage){
        english=false;
        _chinese=next;
      }
      if(snapshot.mode['type']!=_mode['type']){
        if(snapshot.rawInput.isNotEmpty) editor.setComposingText('');
        _poll?.cancel();
        snapshot=bridge.setMode(_mode);

      }
    }
    kind=next;
    shift=expanded=false;
    _loadLayout();
    notifyListeners();
  }

  void expand(bool value){
    expanded=value;
    notifyListeners();
  }

  void selectSymbol(String text){
    recent..remove(text)..insert(0,text);
    if(recent.length>50) recent.removeLast();
    dispatch(symbolAction(text));
  }

  void dispatch(KeyAction action){
    editor.performHaptic();
    switch(action.type){
      case 'input':
        final data=action.value as Json;
        if(shift && data['kind']=='char'){
          shift=false;
          input({...data,'ch':(data['ch'] as String).toUpperCase()});
        }else{
          input(data);
        }
      case 'switch_to':switchLayout(KeyboardKind.values.byName(action.value as String));
      case 'resume':switchLayout(_base,preserveLanguage:true);
      case 'schema_switch':
        english=!english;
        switchLayout(_base,preserveLanguage:true);
      case 'select_category':
        category=action.value as int;
        notifyListeners();
      case 'shift':
        shift=!shift;
        notifyListeners();
    }
  }

  void moveCursor(int steps){
    if(snapshot.rawInput.isNotEmpty) input({'kind':'enter'});
    editor.moveCursor(steps);
  }

  void input(Json key){
    final composing=snapshot.rawInput.isNotEmpty;
    if(!composing && key['kind']=='backspace'){
      editor.deleteSurroundingText();

    }
    if(!composing && key['kind']=='enter'){
      editor.performEditorAction();
      return;
    }
    _poll?.cancel();
    if(composing && (key['kind']=='commit_text'||key['kind']=='commit_pair')){
      final result=bridge.handleInput({'kind':snapshot.candidates.isEmpty?'enter':'space'});
      if(result.committedText!=null) editor.commitText(result.committedText!);
      if(result.rawInput.isNotEmpty) editor.commitText(result.rawInput);
    }
    final frame=bridge.handleInput(key);
    fastUs=frame.latencyUs;
    snapshot=frame;
    final commit=frame.committedText;
    if(commit!=null && commit.isNotEmpty){
      editor.commitText(commit);
      if(key['kind']=='commit_pair') editor.moveCursor(-(key['close'] as String).characters.length);
    }
    if(frame.preedit.isNotEmpty || (composing && (commit==null||commit.isEmpty))){
      editor.setComposingText(frame.preedit);
    }
    if(frame.candidates.isEmpty||key['kind']=='select_candidate') expanded=false;
    notifyListeners();
    if(editor case final ImeHostChannel host){
      WidgetsBinding.instance.addPostFrameCallback((_){
        if(!_disposed) host.reportTelemetry(frame.latencyUs);
      });
    }
    if(!isPreview && key['kind']!='clear'){
      _poll=Timer.periodic(const Duration(milliseconds:5),(timer){
        final refined=bridge.pollAi();
        if(timer.tick>=24) timer.cancel();
        // A refinement may update ranks but must never replay a commit.
        if(refined==null || refined.generation!=snapshot.generation) return;
        timer.cancel();
        snapshot=refined;
        if(refined.candidates.isEmpty) expanded=false;
        notifyListeners();
      });
    }
  }

  void resetSession(){
    _poll?.cancel();
    bridge.handleInput({'kind':'clear'});
    snapshot=EngineSnapshot(mode:_mode);
    expanded=shift=false;
    fastUs=0;
    notifyListeners();
  }
  bool _disposed=false;
  @override
  void dispose(){
    _disposed=true;
    _poll?.cancel();
    bridge.dispose();
    super.dispose();
  }
}
