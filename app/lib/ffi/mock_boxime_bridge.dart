part of 'boxime_ffi.dart';

/// Offline preview using serialized Rust layouts and a small sample vocabulary.
class MockBoximeBridge with _StaticLayout implements BoximeBridge {
  Json _mode=const {'type':'pinyin_t9'};
  String _raw='';
  int _generation=0;
  bool _more=false;
  final Set<String> _demoted = {};
  static const _samples={
    '64':'你 尼 拟 泥 妮 倪 逆 迷 米 秘 密 蜜',
    'mi':'米 迷 秘 密 蜜',
    '5426':'叫 连 见 聊',
    'jian':'见 间 件', 'jiao':'叫 交 教', 'lian':'连 脸 练', 'liao':'聊 了 料',
    'ni':'你 尼 拟 泥 妮 倪 逆 倪好 霓 腻',
    '64426':'你好 你号 拟好','nihao':'你好 你号 拟好',
    '6666':'默默 陌陌 嬷嬷 摸摸 脉脉 墨墨',
    '45':'后来 根据 国家 感觉 更加',
    'hl':'后来 好了',
    'gj':'根据 国家',
    '426':'好 号 浩 豪','hao':'好 号 浩 豪',
    '94664':'中 钟 种 重','zhong':'中 钟 种 重',
    '94664486':'中国 中国人','zhongguo':'中国 中国人',
  };
  static const _preedits={
    '5426':'jiao','64':'ni','ni':'ni','64426':"ni'hao",'nihao':"ni'hao",
    '6666':"mo'mo",'45':"h'l",'426':'hao','hao':'hao','94664':'zhong',
    '94664486':"zhong'guo",'zhongguo':"zhong'guo",
  };
  static const _sidebarSamples = {
    '45': ['g', 'h'],
    '64': ['mi', 'ni'],
    '6666': ['mo', 'no', 'o'],
    '5426': ['jian', 'jiao', 'lian', 'liao'],
  };
  static const _t9Fallback={'2':'a','3':'d','4':'g','5':'j','6':'m','7':'p','8':'t','9':'w'};
  static String _t9Pinyin(String raw)=>raw.split('').map((c)=>_t9Fallback[c]??c).join("'");
  static const _singles='你的我他好是和中人了来有为这在上大国个到说们要会也能你们早安世界今天明天输入法见爱很高兴认识再';
  @override
  EngineSnapshot setMode(Json mode){ _mode=mode; _raw=''; _more=false; return EngineSnapshot(mode:mode,generation:++_generation,backendTag:'preview'); }

  List<String> get _choices {
    if(_raw.isEmpty) return [];
    if(_mode['type']=='english') return [_raw];
    final words=_samples[_raw]?.split(' ')??const <String>[];
    final includeRaw = _mode['type'] != 'pinyin_t9' && words.isEmpty;
    final list = {...words, if (includeRaw) _raw, ..._singles.split('').take(_more?_singles.length:26)}.toList();
    if (_demoted.isNotEmpty) {
      final normal = [for (final w in list) if (!_demoted.contains(w)) w];
      final demoted = [for (final w in list) if (_demoted.contains(w)) w];
      return [...normal, ...demoted];
    }
    return list;
  }

  @override
  EngineSnapshot handleInput(Json input){
    final clock=Stopwatch()..start();
    String? commit;
    final kind=input['kind'];
    switch(kind){
      case 'char':_raw+=input['ch'] as String;
      case 't9_digit':_raw+=input['digit'].toString();
      case 'segment':if(_raw.isNotEmpty) _raw+="'";
      case 'backspace':if(_raw.isNotEmpty) _raw=_raw.substring(0,_raw.length-1);
      case 'begin_session':
      case 'clear':_raw='';
      case 'load_more_singles':_more=true;
      case 'select_possible_syllable':
        final options = _sidebarSamples[_raw] ?? const <String>[];
        final idx = input['index'] as int;
        if (idx >= 0 && idx < options.length) {
          _raw = _raw == '45' ? ['gj', 'hl'][idx] : options[idx];
        }
      case 'select_candidate':commit=_choices[input['index'] as int];
      case 'demote_candidate':
        final idx = input['index'] as int;
        if (idx >= 0 && idx < _choices.length) _demoted.add(_choices[idx]);
      case 'space':
        commit = _mode['type'] == 'english' ? '$_raw ' : (_choices.firstOrNull ?? ' ');
      case 'enter':
        commit = _raw.isEmpty
            ? '\n'
            : _mode['type'] == 'pinyin_t9'
                ? (_choices.firstOrNull ?? _t9Pinyin(_raw))
                : _raw;
      case 'commit_text':commit=(_choices.firstOrNull??'')+(input['text'] as String);
      case 'commit_pair':commit=(_choices.firstOrNull??'')+(input['open'] as String)+(input['close'] as String);
    }
    if(commit!=null) _raw='';
    if(kind!='load_more_singles') _more=false;
    final choices=_choices;
    final candidates=List.generate(choices.length,(i)=>Candidate(id:i,text:choices[i],consumedLen:_raw.length));
    final preedit=_mode['type']=='english'?_raw:(_preedits[_raw]??(_mode['type']=='pinyin_t9'?_t9Pinyin(_raw):_raw));
    return EngineSnapshot(generation:++_generation,mode:_mode,rawInput:_raw,preedit:preedit,
      candidates:candidates,possibleSyllables:[
        for (final s in _sidebarSamples[_raw] ?? const <String>[])
          PossibleSyllable(0, s.length, s, s.length.toDouble()),
      ],
      hasMoreSingles:!_more&&choices.length>1,committedText:commit,
      latencyUs:clock.elapsedMicroseconds,backendTag:'preview');
  }
  @override
  EngineSnapshot? pollAi()=>null;
  @override
  bool resetLearning(){ _demoted.clear(); return true; }
  @override
  bool updateConfig(Json configPatch)=>true;
  @override
  bool reloadLexicon({String? lexiconPath, String? emojiMapPath}) => true;
  @override
  Json compileLexiconDir(String sourceDir, String outBxlexPath) =>
      const {'ok': false, 'error': '离线预览模式不支持编译词库'};
  @override
  Json compileLexiconSchema(String sourceDir, String? schemaId, String outBxlexPath) =>
      const {'ok': false, 'error': '离线预览模式不支持编译词库'};
  @override
  bool attachAi(String modelDir, {String? ortLibPath}) => false;
  @override
  Json aiStatus() => const {'state': 'idle', 'backend': 'preview', 'has_static_lm': false};
  @override
  void dispose(){}

}

mixin _StaticLayout implements BoximeBridge {
  static final _bottom=jsonDecode(fixtures.qwertyBottom) as Json;
  static final _palettes=jsonDecode(fixtures.palettes) as Json;
  @override
  KeyboardSpec layout(KeyboardKind kind,LayoutPreferences prefs,{bool halfWidth=false}){
    final spec=jsonDecode(switch(kind){
      KeyboardKind.t9=>fixtures.t9,KeyboardKind.qwerty=>fixtures.qwerty,
      KeyboardKind.number=>fixtures.number,KeyboardKind.emoji=>fixtures.emoji,
      _=>fixtures.symbol,
    }) as Json;
    final rows=spec['rows'] as List;
    final right=prefs.schemaSwitchOnRight;
    if(kind==KeyboardKind.qwerty){
      rows[3]=_bottom['$halfWidth-$right-${prefs.showDot}-${prefs.showComma}'];
    }else if(kind==KeyboardKind.t9){
      if(right) rows[3]=jsonDecode(fixtures.rightT9);
      if(halfWidth) ((rows[0] as Json)['keys'] as List)[0]=jsonDecode(fixtures.halfSide);
    }else if(kind==KeyboardKind.number && right){
      rows[3]=jsonDecode(fixtures.rightNumber);
    }
    return KeyboardSpec.fromJson(spec);
  }

  @override
  ThemePalette palette(ThemeStyle style,bool dark,{int seed=dynamicSeed})=>
    ThemePalette.fromJson(_palettes['${style.wire}-$dark'] as Json);

  @override
  KeyBubbleGeometry bubble(Rect key,double width,int count,{double cornerRadius=0}){
    width=math.max(0,width);
    count=math.max(1,count);
    final margin=math.min(6.0,width/2);
    final avail=math.max(0.0,width-margin*2);
    final pad=math.min(5.0,avail*0.25);
    final w=math.min(avail,42.0*count+pad*2);
    final cell=math.max(0.0,w-pad*2)/count;
    final center=key.center.dx;
    final maxLeft=margin+math.max(0.0,avail-w);
    final x=(center-w*0.5).clamp(margin,maxLeft);
    final defIdx=count==3?1:0;
    final anchor=x+pad+cell*(defIdx+0.5);
    return KeyBubbleGeometry(Rect.fromLTWH(x,key.top-6-48,w,48),pad,anchor,key.top,6,count,defIdx,false);
  }
  @override
  bool isSwipeUp(double dx,double dy,double height,{double ratio=1,double directionTan=1.5,double slop=8}){
    final distance=height*(ratio.isNaN?1:ratio.clamp(0.4,1.5));
    final slope=directionTan.isNaN?1.5:directionTan.clamp(0.5,4.0);
    return dy>0 && dy>=math.max(distance,slop*2) && dy>=dx.abs()*slope;
  }
}
