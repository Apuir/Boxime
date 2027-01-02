import 'dart:ui';
import 'engine.dart';

enum KeyboardKind { t9, qwerty, handwriting, number, symbol, emoji }
enum ThemeStyle {
  craft('craft'), classicCrisp('classic_crisp'), dynamic('dynamic');
  const ThemeStyle(this.wire);
  final String wire;
}

class LayoutPreferences {
  final bool schemaSwitchOnRight, showDot, showComma;
  final Map<String,String>? qwertyAltSymbols;
  final Map<int,String>? t9LetterGroups;
  final List<String>? t9SidebarSymbols, numberSidebarSymbols;
  const LayoutPreferences({this.schemaSwitchOnRight=false,this.showDot=true,this.showComma=true,
    this.qwertyAltSymbols,this.t9LetterGroups,this.t9SidebarSymbols,this.numberSidebarSymbols});

  factory LayoutPreferences.fromJson(Json j){
    final bottom = j['bottom_row'] as Json?;
    return LayoutPreferences(
      schemaSwitchOnRight:bottom?['schema_switch_on_right'] as bool? ?? false,
      showDot:bottom?['show_dot'] as bool? ?? true,showComma:bottom?['show_comma'] as bool? ?? true,
      qwertyAltSymbols:(j['qwerty_alt_symbols'] as Json?)?.cast<String,String>(),
      t9LetterGroups:(j['t9_letter_groups'] as Json?)?.map((k,v)=>MapEntry(int.parse(k),v as String)),
      t9SidebarSymbols:(j['t9_sidebar_symbols'] as List?)?.cast<String>(),
      numberSidebarSymbols:(j['number_sidebar_symbols'] as List?)?.cast<String>(),
    );
  }
  Json toJson()=> {
    'bottom_row':{'schema_switch_on_right':schemaSwitchOnRight,'show_dot':showDot,'show_comma':showComma},
    if(qwertyAltSymbols!=null)'qwerty_alt_symbols': qwertyAltSymbols,
    if(t9LetterGroups!=null)'t9_letter_groups': t9LetterGroups!.map((k,v)=>MapEntry(k.toString(),v)),
    if(t9SidebarSymbols!=null)'t9_sidebar_symbols':t9SidebarSymbols,
    if(numberSidebarSymbols!=null)'number_sidebar_symbols':numberSidebarSymbols,
  };

  LayoutPreferences copyWith({bool? right,bool? dot,bool? comma})=>LayoutPreferences(
    schemaSwitchOnRight:right??schemaSwitchOnRight,showDot:dot??showDot,showComma:comma??showComma,
    qwertyAltSymbols:qwertyAltSymbols,t9LetterGroups:t9LetterGroups,t9SidebarSymbols:t9SidebarSymbols,
    numberSidebarSymbols:numberSidebarSymbols);
}

class KeyboardSpec {
  final KeyboardKind kind;
  final List<KeyRow> rows;
  KeyboardSpec.fromJson(Json j):kind=KeyboardKind.values.byName(j['kind'] as String),
    rows=decodeList(j['rows'],KeyRow.fromJson);
}

class KeyRow {
  final double leftInset;
  final List<KeySpec> keys;
  KeyRow.fromJson(Json j):leftInset=(j['left_inset'] as num).toDouble(),
    keys=decodeList(j['keys'],KeySpec.fromJson);
}

class KeySpec {
  final double width;
  final int rowSpan;
  final KeyVisual visual;
  final String label;
  final String? alt;
  final KeyAction? action, swipeUp;
  final List<KeyBubbleItem> bubble;
  KeySpec.fromJson(Json j):width=(j['width'] as num).toDouble(),rowSpan=j['row_span'] as int,
    visual=KeyVisual.fromJson(j['visual'] as Json), label=j['label'] as String,alt=j['alt'] as String?,
    action=j['action']==null?null:KeyAction.fromJson(j['action'] as Json),
    swipeUp=j['swipe_up']==null?null:KeyAction.fromJson(j['swipe_up'] as Json),
    bubble=decodeList(j['bubble'],KeyBubbleItem.fromJson);
}

class KeyVisual {
  final String type;
  final int columns, visibleRows;
  final bool scrollable;
  final List<KeyBubbleItem> items;
  final List<SymbolCategory> categories;
  KeyVisual.fromJson(Json j):type=j['type'] as String,columns=j['columns'] as int? ?? 1,
    visibleRows=j['visible_rows'] as int? ?? 1, scrollable=j['scrollable'] as bool? ?? true,
    items=decodeList(j['items']??[],KeyBubbleItem.fromJson),
    categories=decodeList(j['categories']??[],SymbolCategory.fromJson);
}

class KeyAction {
  final String type;
  final Object? value;
  const KeyAction(this.type,[this.value]);
  KeyAction.fromJson(Json j):this(j['type'] as String,j['value']);
  KeyAction.input(String kind,[Json args=const {}]):this('input',{'kind':kind,...args});
}

class KeyBubbleItem {
  final String label;
  final KeyAction action;
  const KeyBubbleItem(this.label,this.action);
  KeyBubbleItem.fromJson(Json j):this(j['label'] as String,KeyAction.fromJson(j['action'] as Json));
}

class SymbolCategory {
  final String name;
  final List<String> symbols;
  SymbolCategory.fromJson(Json j):name=j['name'] as String,symbols=(j['symbols'] as List).cast<String>();
}

class ThemePalette {
  final Color keyboardBg,keyBg,functionKeyBg,keyPressed,keyText,hintText,accent,accentText,keyShadow;
  final double cornerRadiusDp,elevationDp;
  const ThemePalette.direct({
    required this.keyboardBg,
    required this.keyBg,
    required this.functionKeyBg,
    required this.keyPressed,
    required this.keyText,
    required this.hintText,
    required this.accent,
    required this.accentText,
    required this.keyShadow,
    required this.cornerRadiusDp,
    required this.elevationDp,
  });
  ThemePalette.fromJson(Json j):keyboardBg=Color(j['keyboard_bg'] as int),keyBg=Color(j['key_bg'] as int),
    functionKeyBg=Color(j['function_key_bg'] as int),keyPressed=Color(j['key_pressed'] as int),
    keyText=Color(j['key_text'] as int),hintText=Color(j['hint_text'] as int),
    accent=Color(j['accent'] as int),accentText=Color(j['accent_text'] as int),
    keyShadow=Color(j['key_shadow'] as int),cornerRadiusDp=(j['corner_radius_dp'] as num).toDouble(),
    elevationDp=(j['elevation_dp'] as num).toDouble();

  Map<String, num> toJson() => {
    'keyboard_bg': keyboardBg.toARGB32(),
    'key_bg': keyBg.toARGB32(),
    'function_key_bg': functionKeyBg.toARGB32(),
    'key_pressed': keyPressed.toARGB32(),
    'key_text': keyText.toARGB32(),
    'hint_text': hintText.toARGB32(),
    'accent': accent.toARGB32(),
    'accent_text': accentText.toARGB32(),
    'key_shadow': keyShadow.toARGB32(),
    'corner_radius_dp': cornerRadiusDp,
    'elevation_dp': elevationDp,
  };
}

class KeyBubbleGeometry {
  final Rect body;
  final double padding,pointerX,pointerY,pointerHalfWidth;
  final int itemCount,defaultIndex;
  final bool reversed;
  const KeyBubbleGeometry(this.body,this.padding,this.pointerX,this.pointerY,
    this.pointerHalfWidth,this.itemCount,this.defaultIndex,this.reversed);
  factory KeyBubbleGeometry.fromJson(Json j){
    final b=j['body'] as Json;
    return KeyBubbleGeometry(Rect.fromLTWH((b['left'] as num).toDouble(),(b['top'] as num).toDouble(),
      (b['width'] as num).toDouble(),(b['height'] as num).toDouble()),
      (j['padding'] as num? ?? 5).toDouble(),
      (j['pointer_x'] as num).toDouble(),(j['pointer_y'] as num).toDouble(),
      (j['pointer_half_width'] as num).toDouble(), j['item_count'] as int,
      j['default_index'] as int? ?? 0, j['reversed'] as bool? ?? false);
  }
  int hitIndex(double x){
    final inner=body.width-padding*2;
    if(inner<=0) return defaultIndex.clamp(0,itemCount-1);
    final fraction=((x-(body.left+padding))/inner).clamp(0.0,1.0);
    return (fraction*itemCount).floor().clamp(0,itemCount-1);
  }
}
