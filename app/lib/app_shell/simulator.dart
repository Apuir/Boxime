import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ffi/boxime_ffi.dart';
import '../keyboard/boxime_keyboard_view.dart';
import '../keyboard/keyboard_controller.dart';
import '../models/layout.dart';
import 'simulator_editor.dart';

const _setupChannel = MethodChannel('com.boxime.ime/setup');

class BoximeApp extends StatefulWidget {
  final BoximeBridge? bridge;
  const BoximeApp({super.key,this.bridge});
  @override
  State<BoximeApp> createState()=>_BoximeAppState();
}

class _BoximeAppState extends State<BoximeApp> {
  late final editor=SimulatorEditor(()=>c.switchLayout(c.kind==KeyboardKind.t9?KeyboardKind.qwerty:KeyboardKind.t9));
  late final KeyboardController c=KeyboardController(widget.bridge??BoximeBridge.open(),editor);

  @override
  void dispose(){c.dispose();editor.dispose();super.dispose();}

  @override
  Widget build(BuildContext context)=>ListenableBuilder(listenable:c,builder:(_,_){
    final p=c.palette;
    final scheme=ColorScheme.fromSeed(seedColor:p.accent,brightness:c.dark?Brightness.dark:Brightness.light,
      surface:p.keyBg,onSurface:p.keyText);
    final canvas=Color.lerp(p.keyboardBg,p.keyBg,0.56)!;
    return MaterialApp(title:'Boxime',debugShowCheckedModeBanner:false,
      theme:ThemeData(colorScheme:scheme,scaffoldBackgroundColor:canvas,
        dividerColor:p.keyShadow.withValues(alpha:0.45)),
      home:Scaffold(body:SafeArea(child:LayoutBuilder(builder:(context,box){
        final wide=box.maxWidth>=870;
        final pad=wide?32.0:12.0;
        return Center(child:ConstrainedBox(constraints:const BoxConstraints(maxWidth:1100),
          child:SingleChildScrollView(padding:EdgeInsets.fromLTRB(pad,18,pad,22),child:Column(children:[
            Row(children:[
              Container(height:42,width:42,decoration:BoxDecoration(color:p.accent,borderRadius:BorderRadius.circular(13)),
                child:Icon(Icons.keyboard_alt_outlined,color:p.accentText)),
              const SizedBox(width:12),
              const Text('Boxime',style:TextStyle(fontSize:26,fontWeight:FontWeight.w800,letterSpacing:-1)),
              const Spacer(),
              IconButton(tooltip:c.dark?'Light':'Dark',onPressed:()=>c.appearance(c.style,!c.dark),
                icon:Icon(c.dark?Icons.light_mode_outlined:Icons.dark_mode_outlined)),
              if(!wide) IconButton(tooltip:'Settings',onPressed:()=>showModalBottomSheet<void>(
                context:context,showDragHandle:true,isScrollControlled:true,useSafeArea:true,
                builder:(_)=>SingleChildScrollView(child:ListenableBuilder(listenable:c,
                  builder:(_,_)=>_Settings(c)))),icon:const Icon(Icons.tune_rounded)),
            ]),
            SizedBox(height:wide?26:14),
            if(Platform.isAndroid) ...[
              Material(
                color: p.keyBg,
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Row(children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.accentText,
                        ),
                        onPressed: () => _setupChannel.invokeMethod<void>('openImeSettings'),
                        icon: const Icon(Icons.settings_outlined, size: 18),
                        label: const Text('启用输入法'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _setupChannel.invokeMethod<void>('showImePicker'),
                        icon: const Icon(Icons.keyboard_alt_outlined, size: 18),
                        label: const Text('切换 Boxime'),
                      ),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 14),
            ],
            Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Expanded(flex:6,child:_simulator()),
              if(wide)...[const SizedBox(width:24),Expanded(flex:4,child:_Settings(c))],
            ]),
          ]))));
      }))));
  });

  Widget _simulator(){
    final p=c.palette;
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[
        const Text('Simulator',style:TextStyle(fontSize:21,fontWeight:FontWeight.bold)),
        const Spacer(),
        Icon(Icons.circle,size:8,color:c.isPreview?p.accent:Colors.green),
        const SizedBox(width:7),
        Text(c.isPreview?'Preview engine':'Rust FFI',style:TextStyle(fontSize:13,color:p.hintText)),
      ]),
      const SizedBox(height:14),
      TextField(controller:editor,keyboardType:TextInputType.none,showCursor:true,
        minLines:3,maxLines:3,style:const TextStyle(fontSize:20),
        onTap:(){if(c.snapshot.rawInput.isNotEmpty)c.resetSession(clearEditorComposing:true);},
        decoration:InputDecoration(filled:true,fillColor:p.keyBg,
          border:OutlineInputBorder(borderSide:BorderSide.none,borderRadius:BorderRadius.circular(18)),
          contentPadding:const EdgeInsets.all(18),hintText:'Try nihao or 64426',
          hintStyle:TextStyle(fontSize:17,color:p.hintText.withValues(alpha:0.72)),
          suffixIcon:IconButton(tooltip:'Clear text',icon:const Icon(Icons.clear_rounded,size:19),
            onPressed:(){editor.clear();c.resetSession();}))),
      const SizedBox(height:16),
      DecoratedBox(decoration:BoxDecoration(color:p.keyboardBg,borderRadius:BorderRadius.circular(14)),
        child:Padding(padding:const EdgeInsets.all(4),child:Row(children:[
          for(final (kind,label) in const [(KeyboardKind.t9,'T9'),(KeyboardKind.qwerty,'Qwerty'),
            (KeyboardKind.number,'Number'),(KeyboardKind.symbol,'Symbol')])
            Expanded(child:Material(color:c.kind==kind?p.keyBg:Colors.transparent,borderRadius:BorderRadius.circular(10),
              child:InkWell(onTap:()=>c.switchLayout(kind),borderRadius:BorderRadius.circular(10),
                child:SizedBox(height:38,child:Center(child:FittedBox(fit:BoxFit.scaleDown,
                  child:Text(label,style:TextStyle(fontWeight:c.kind==kind?FontWeight.w700:FontWeight.w500,
                    color:c.kind==kind?p.keyText:p.hintText)))))))),
        ]))),
      const SizedBox(height:8),
      SizedBox(height:BoximeKeyboardView.height,
        child:BoximeKeyboardView(c,cardRadius:BorderRadius.circular(18))),
      Padding(padding:const EdgeInsets.symmetric(horizontal:6,vertical:14),
        child:Row(children:[Icon(Icons.speed_rounded,size:18,color:p.hintText),const SizedBox(width:8),
          Text('Frame 0   ${c.fastUs} µs',style:TextStyle(color:p.hintText,fontSize:13)),
          const Spacer(),Text('Frame 1   ${c.snapshot.stage=="ai_refined_frame1"?"${c.snapshot.latencyUs} µs":"—"}',
            style:TextStyle(color:p.hintText,fontSize:13))])),
    ]);
  }
}

class _Settings extends StatelessWidget {
  final KeyboardController c;
  const _Settings(this.c);
  @override
  Widget build(BuildContext context){
    final p=c.palette;
    final prefs=c.preferences;
    Widget title(String label)=>Padding(padding:const EdgeInsets.only(top:10,bottom:7),
      child:Text(label,style:const TextStyle(fontSize:16,fontWeight:FontWeight.bold)));
    Widget toggle(String label,bool value,ValueChanged<bool> change)=>SwitchListTile.adaptive(
      contentPadding:EdgeInsets.zero,dense:true,title:Text(label),value:value,onChanged:change);
    Widget status(String name,String value)=>Padding(padding:const EdgeInsets.symmetric(vertical:7),
      child:Row(children:[Text(name),const Spacer(),Flexible(child:Text(value,overflow:TextOverflow.ellipsis,
        style:TextStyle(color:p.hintText)))]));
    return Material(color:p.keyBg,borderRadius:BorderRadius.circular(20),
      child:Padding(padding:const EdgeInsets.all(20),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        const Text('Settings',style:TextStyle(fontSize:21,fontWeight:FontWeight.bold)),
        title('Appearance'),
        Wrap(spacing:6,children:[
          for(final (style,name) in const [(ThemeStyle.craft,'Craft'),(ThemeStyle.classicCrisp,'Classic Crisp'),
            (ThemeStyle.dynamic,'Dynamic')])
            ChoiceChip(showCheckmark:false,label:Text(name),selected:c.style==style,
              selectedColor:p.accent,labelStyle:TextStyle(fontSize:13,color:c.style==style?p.accentText:p.keyText),
              onSelected:(_)=>c.appearance(style,c.dark)),
        ]),
        toggle('Dark mode',c.dark,(v)=>c.appearance(c.style,v)),
        const Divider(),
        title('Bottom Row'),
        toggle('Swap 中/英 and 123',prefs.schemaSwitchOnRight,(v)=>c.customize(prefs.copyWith(right:v))),
        toggle('Show period',prefs.showDot,(v)=>c.customize(prefs.copyWith(dot:v))),
        toggle('Show comma',prefs.showComma,(v)=>c.customize(prefs.copyWith(comma:v))),
        const Divider(),
        title('Input Engine'),
        status('Mode',c.english?'English':c.kind==KeyboardKind.t9?'Pinyin T9':c.kind.name),
        status('AI / NPU',c.isPreview?'预览模式':(c.snapshot.backendTag=='idle'||c.snapshot.backendTag=='decoder'?'未加载模型（本地解码）':c.snapshot.backendTag)),
      ])));
  }
}
