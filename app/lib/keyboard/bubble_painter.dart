import 'package:flutter/material.dart';

import '../models/layout.dart';

class BubblePainter extends CustomPainter {
  final KeyBubbleGeometry geometry;
  final List<KeyBubbleItem> items;
  final int selected;
  final ThemePalette palette;
  BubblePainter(this.geometry,this.items,this.selected,this.palette);

  @override
  void paint(Canvas canvas,Size size){
    final g=geometry;
    final body=g.body;
    final shape=Path()
      ..addRRect(RRect.fromRectAndRadius(body,Radius.circular(palette.cornerRadiusDp)))
      ..moveTo(g.pointerX-g.pointerHalfWidth,body.bottom-2)
      ..lineTo(g.pointerX,g.pointerY)
      ..lineTo(g.pointerX+g.pointerHalfWidth,body.bottom-2)
      ..close();
    canvas.drawShadow(shape,Colors.black54,4,false);
    canvas.drawPath(shape,Paint()..color=palette.keyBg);
    final width=body.width/items.length;
    for(var i=0;i<items.length;i++){
      final item=Rect.fromLTWH(body.left+i*width,body.top,width,body.height);
      if(i==selected){
        canvas.drawRRect(RRect.fromRectAndRadius(item.deflate(3),const Radius.circular(8)),
          Paint()..color=palette.accent);
      }
      final text=TextPainter(text:TextSpan(text:items[i].label,
        style:TextStyle(color:i==selected?palette.accentText:palette.keyText,
          fontSize:21,fontWeight:FontWeight.w500)),maxLines:1,textDirection:TextDirection.ltr)
        ..layout(maxWidth:width);
      text.paint(canvas,item.center-text.size.center(Offset.zero));
      text.dispose();
    }
  }
  @override
  bool shouldRepaint(BubblePainter old)=>geometry!=old.geometry||selected!=old.selected||palette!=old.palette||items!=old.items;
}
