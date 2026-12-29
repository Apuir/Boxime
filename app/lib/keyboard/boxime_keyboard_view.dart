import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/layout.dart';
import 'bubble_painter.dart';
import 'candidate_bar.dart';
import 'keyboard_controller.dart';
import 'nav_shortcut_bar.dart';

class BoximeKeyboardView extends StatefulWidget {
  final KeyboardController controller;
  final bool showTelemetry;
  static const height=CandidateBar.height+4*58+NavShortcutBar.height;
  const BoximeKeyboardView(this.controller,{super.key,this.showTelemetry=false});
  @override
  State<BoximeKeyboardView> createState()=>_KeyboardState();
}

class _Press {
  final KeySpec key;
  final int pointer;
  final Offset start;
  final Rect bounds;
  final List<KeyBubbleItem> choices;
  final KeyBubbleGeometry? geometry;
  int selected=0;
  bool swipe=false;
  _Press(this.key,this.pointer,this.start,this.bounds,this.choices,this.geometry);
}

class _KeyboardState extends State<BoximeKeyboardView> {
  KeyboardController get c=>widget.controller;
  ThemePalette get p=>c.palette;
  final _press=ValueNotifier<_Press?>(null);
  final _bubble=ValueNotifier<BubblePainter?>(null);

  @override
  void dispose(){
    _press.dispose();
    _bubble.dispose();
    super.dispose();
  }

  void _down(KeySpec key,Rect bounds,double width,PointerDownEvent event){
    if(_press.value!=null) return;
    final choices=key.bubble.isNotEmpty ? key.bubble : [
      if(key.visual.type=='normal' && key.label!='空格') KeyBubbleItem(key.label,key.action!),
      if(key.alt!=null && key.swipeUp!=null) KeyBubbleItem(key.alt!,key.swipeUp!),
    ];
    final g=choices.isEmpty?null:c.bridge.bubble(bounds,width,choices.length,cornerRadius:p.cornerRadiusDp);
    final press=_Press(key,event.pointer,event.position,bounds,choices,g);
    _press.value=press;
    if(g!=null) _bubble.value=BubblePainter(g,choices,0,p);
  }

  void _move(PointerEvent e){
    final press=_press.value;
    if(press==null||press.pointer!=e.pointer) return;
    final delta=e.position-press.start;
    press.swipe=press.key.swipeUp!=null && c.bridge.isSwipeUp(delta.dx,-delta.dy,press.bounds.height);
    final g=press.geometry;
    if(g==null) return;
    final i=press.swipe?1:delta.dx.abs()>=8?g.hitIndex(press.bounds.center.dx+delta.dx):0;
    if(i==press.selected) return;
    press.selected=i;
    _bubble.value=BubblePainter(g,press.choices,i,p);
  }

  void _end(PointerEvent e,{bool cancel=false}){
    final press=_press.value;
    if(press==null||press.pointer!=e.pointer) return;
    if(!cancel) _move(e);
    _press.value=null;
    _bubble.value=null;
    if(cancel) return;
    c.dispatch(press.swipe?press.key.swipeUp!:
      press.selected==0?press.key.action!:press.choices[press.selected].action);
  }

  @override
  Widget build(BuildContext context)=>ListenableBuilder(listenable:c,builder:(_,_)=>
    Material(color:p.keyboardBg,child:DefaultTextStyle(
      style:TextStyle(color:p.keyText,fontSize:17),
      child:LayoutBuilder(builder:(_,box){
        final height=box.hasBoundedHeight?box.maxHeight:BoximeKeyboardView.height;
        final nav=math.max(NavShortcutBar.height,MediaQuery.viewPaddingOf(context).bottom);
        final rowHeight=(height-nav-CandidateBar.height)/c.spec.rows.length;
        if(rowHeight<=0) return const SizedBox.shrink();
        return SizedBox(height:height,child:Stack(children:[
          Positioned(left:0,right:0,top:0,height:c.expanded?height-nav:CandidateBar.height,
            child:CandidateBar(c,showTelemetry:widget.showTelemetry)),
          if(!c.expanded) ..._rows(box.maxWidth,rowHeight),
          Positioned(left:0,right:0,bottom:0,height:nav,child:NavShortcutBar(
            palette:p,onMove:c.moveCursor,
            left:IconButton(tooltip:'Switch keyboard',onPressed:c.editor.requestSwitchIme,
              icon:const Icon(Icons.language_rounded)),
            right:IconButton(tooltip:'Punctuation',onPressed:()=>c.switchLayout(
              c.kind==KeyboardKind.symbol?KeyboardKind.t9:KeyboardKind.symbol),
              icon:const Icon(Icons.emoji_symbols_rounded)))),
          Positioned.fill(child:IgnorePointer(child:ValueListenableBuilder(valueListenable:_bubble,
            builder:(_,painter,_)=>CustomPaint(painter:painter)))),
        ]));
      }),
    )));

  Iterable<Widget> _rows(double width,double height) sync*{
    for(final (i,row) in c.spec.rows.indexed){
      var x=row.leftInset*width;
      for(final key in row.keys){
        final rect=Rect.fromLTWH(x,CandidateBar.height+i*height,key.width*width,key.rowSpan*height);
        x+=rect.width;
        yield Positioned.fromRect(rect:rect,child:switch(key.visual.type){
          'side_panel'=>_side(key.visual),
          'symbol_grid'=>_grid(key.visual),
          _=>_key(key,rect,width),
        });
      }
    }
  }

  Widget _side(KeyVisual v){
    final syllables=c.snapshot.possibleSyllables;
    final items=c.kind==KeyboardKind.t9&&syllables.isNotEmpty?
      [for(final (i,s) in syllables.indexed)
        KeyBubbleItem(s.syllable,KeyAction.input('select_possible_syllable',{'index':i}))]:v.items;
    return Container(margin:const EdgeInsets.all(3),clipBehavior:Clip.antiAlias,
      decoration:BoxDecoration(color:p.functionKeyBg,borderRadius:BorderRadius.circular(p.cornerRadiusDp)),
      child:LayoutBuilder(builder:(_,box)=>ListView.builder(
        key:ValueKey((c.kind,syllables.isNotEmpty)),padding:EdgeInsets.zero,
        itemExtent:box.maxHeight/v.visibleRows,itemCount:items.length,
        itemBuilder:(_,i){
          final selected=items[i].action.type=='select_category'&&i==c.category;
          return InkWell(onTap:()=>c.dispatch(items[i].action),child:ColoredBox(
            color:selected?p.keyPressed:Colors.transparent,
            child:Center(child:FittedBox(fit:BoxFit.scaleDown,child:Text(items[i].label,
              style:TextStyle(color:p.keyText,fontSize:c.kind==KeyboardKind.symbol?14:19))))));
        })));
  }

  Widget _grid(KeyVisual v){
    final symbols=c.category==0?c.recent:v.categories[c.category].symbols;
    if(symbols.isEmpty) return const Center(child:Text('No recent symbols'));
    return LayoutBuilder(builder:(_,box)=>GridView.builder(
      key:ValueKey(c.category),padding:EdgeInsets.zero,
      physics:v.scrollable?null:const NeverScrollableScrollPhysics(),
      gridDelegate:SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount:v.columns,
        mainAxisExtent:box.maxHeight/v.visibleRows),
      itemCount:symbols.length,itemBuilder:(_,i)=>Padding(padding:const EdgeInsets.all(2),
        child:Material(borderRadius:BorderRadius.circular(p.cornerRadiusDp),color:p.keyBg,
          child:InkWell(onTap:()=>c.selectSymbol(symbols[i]),child:Center(
            child:FittedBox(fit:BoxFit.scaleDown,child:Text(symbols[i],style:TextStyle(fontSize:19,color:p.keyText)))))))));
  }

  Widget _key(KeySpec key,Rect rect,double width){
    final accent=key.visual.type=='accent'||(key.label=='⇧' && c.shift);
    final function=key.visual.type=='function';
    final ink=accent?p.accentText:p.keyText;
    final icon=switch(key.label){
      '⌫'=>Icons.backspace_outlined,'↵'=>Icons.keyboard_return_rounded,'⇧'=>Icons.arrow_upward_rounded,_=>null};
    final label=c.shift?key.label.toUpperCase():key.label;
    return Semantics(button:true,label:key.label,onTap:()=>c.dispatch(key.action!),
      child:Listener(behavior:HitTestBehavior.opaque,onPointerDown:(e)=>_down(key,rect,width,e),
        onPointerMove:_move,onPointerUp:_end,onPointerCancel:(e)=>_end(e,cancel:true),
        child:ValueListenableBuilder(valueListenable:_press,builder:(_,pressed,child){
          final down=pressed?.key==key;
          return Container(margin:const EdgeInsets.symmetric(horizontal:2.5,vertical:3),
            decoration:BoxDecoration(
              color:down?p.keyPressed:accent?p.accent:function?p.functionKeyBg:p.keyBg,
              borderRadius:BorderRadius.circular(p.cornerRadiusDp),
              boxShadow:down||p.elevationDp==0?null:[BoxShadow(color:p.keyShadow,offset:Offset(0,p.elevationDp))]),
            child:child);
        },child:ExcludeSemantics(child:Stack(alignment:Alignment.center,children:[
          if(key.alt!=null) Positioned(top:2,right:5,child:Text(key.alt!,style:TextStyle(fontSize:10,color:p.hintText))),
          Positioned.fill(child:Padding(padding:EdgeInsets.fromLTRB(3,key.alt==null?0:7,3,0),
            child:FittedBox(fit:BoxFit.scaleDown,child:icon==null?
              Text(label,style:TextStyle(color:ink,fontSize:function||label=='空格'?15:21,
                fontWeight:FontWeight.w500,letterSpacing:label.length>1?0.3:0)):
              Icon(icon,color:ink,size:23)))),
        ])))));
  }
}
