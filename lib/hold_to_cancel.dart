import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class HoldToCancel extends StatefulWidget{
  final bool enabled;
  final String label;
  final VoidCallback onCancel;
  const HoldToCancel({super.key,required this.enabled,required this.label,required this.onCancel});
  @override State<HoldToCancel> createState()=>_HoldToCancelState();
}
class _HoldToCancelState extends State<HoldToCancel> with SingleTickerProviderStateMixin,WidgetsBindingObserver{
  late final AnimationController progress=AnimationController(vsync:this,duration:const Duration(seconds:3),animationBehavior:AnimationBehavior.preserve);
  Timer? deadline;
  int? pointer;
  bool fired=false;
  Offset? start;
  @override void initState(){super.initState();WidgetsBinding.instance.addObserver(this);}
  void _complete(){
    if(pointer==null||!widget.enabled||fired||!mounted)return;
    final life=WidgetsBinding.instance.lifecycleState;
    if((life!=null&&life!=AppLifecycleState.resumed)||ModalRoute.of(context)?.isCurrent==false){_reset();return;}
    fired=true;deadline=null;progress.stop();progress.value=1;
    HapticFeedback.mediumImpact();
    widget.onCancel();
  }
  void _reset(){deadline?.cancel();deadline=null;pointer=null;start=null;fired=false;progress.reset();}
  @override void didUpdateWidget(covariant HoldToCancel oldWidget){super.didUpdateWidget(oldWidget);if(!widget.enabled&&oldWidget.enabled)_reset();}
  @override void didChangeAppLifecycleState(AppLifecycleState state){if(state!=AppLifecycleState.resumed&&mounted)_reset();}
  @override Widget build(BuildContext context)=>Semantics(label:'${widget.label}，持续按住后取消',button:true,enabled:widget.enabled,child:Listener(
    behavior:HitTestBehavior.opaque,
    onPointerDown:(event){if(!widget.enabled||pointer!=null||fired)return;pointer=event.pointer;start=event.localPosition;progress.forward(from:0);deadline=Timer(const Duration(seconds:3),_complete);},
    onPointerUp:(event){if(event.pointer==pointer)_reset();},
    onPointerCancel:(event){if(event.pointer==pointer)_reset();},
    onPointerMove:(event){if(event.pointer!=pointer)return;final box=context.findRenderObject();if(start==null||(event.localPosition-start!).distance>22||(box is RenderBox&&!(Offset.zero&box.size).contains(event.localPosition)))_reset();},
    child:AnimatedBuilder(animation:progress,builder:(context,_){
      final active=progress.value>0&&progress.value<1;
      final color=widget.enabled?const Color(0xff8063a8):const Color(0xffa99eac);
      return Container(height:44,alignment:Alignment.center,
        decoration:BoxDecoration(borderRadius:BorderRadius.circular(24),
          border:Border.all(color:const Color(0xffddd1ec)),
          color:active?const Color(0xffeee7f7):Colors.transparent),
        child:Row(mainAxisSize:MainAxisSize.min,children:[
        SizedBox(width:18,height:18,child:active?CircularProgressIndicator(value:progress.value,strokeWidth:2,color:color,backgroundColor:color.withValues(alpha:.17)):Icon(Icons.touch_app_outlined,size:17,color:color)),
        const SizedBox(width:7),
        Text(active?'继续按住 ${(3*(1-progress.value)).ceil()} 秒':widget.label,style:TextStyle(color:color,fontSize:13,fontWeight:FontWeight.w500))
      ]));
    })
  ));
  @override void dispose(){WidgetsBinding.instance.removeObserver(this);deadline?.cancel();progress.dispose();super.dispose();}
}
