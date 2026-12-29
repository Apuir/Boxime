import 'package:flutter/gestures.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/layout.dart';

class NavShortcutBar extends StatefulWidget {
  static const height=40.0;
  final Widget left,right;
  final ValueChanged<int> onMove;
  final ThemePalette palette;
  const NavShortcutBar({super.key,required this.palette,required this.left,required this.right,required this.onMove});
  @override
  State<NavShortcutBar> createState()=>_NavShortcutBarState();
}

class _NavShortcutBarState extends State<NavShortcutBar>{
  double _origin=0;
  int _steps=0;
  @override
  Widget build(BuildContext context)=>LayoutBuilder(builder:(_,bounds){
    final width=math.min(56.0,bounds.maxWidth/2);
    return IconTheme(data:IconThemeData(color:widget.palette.hintText,size:20),child:Row(children:[
      SizedBox(width:width,child:widget.left),
      Expanded(child:GestureDetector(
        behavior:HitTestBehavior.opaque,
        dragStartBehavior:DragStartBehavior.down,
        onHorizontalDragStart:(e){_origin=e.globalPosition.dx;_steps=0;},
        onHorizontalDragUpdate:(e){
          final next=((e.globalPosition.dx-_origin)/12).truncate();
          if(next!=_steps) widget.onMove(next-_steps);
          _steps=next;
        },
        child:Center(child:Container(height:4,width:106,
          decoration:BoxDecoration(color:widget.palette.hintText.withValues(alpha:0.55),
            borderRadius:BorderRadius.circular(4)))))),
      SizedBox(width:width,child:widget.right),
    ]));
  });
}
