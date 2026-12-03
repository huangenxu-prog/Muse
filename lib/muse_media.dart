import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'prompt_templates.dart';

const _purple=Color(0xff6e48c2),_pale=Color(0xfff5f4fa),_heading=Color(0xff3b246a),_muted=Color(0xff8063a8),_subtle=Color(0xff9686aa);
String _clock(double sec){final v=math.max(0,sec.floor());return '${(v~/60).toString().padLeft(2,'0')}:${(v%60).toString().padLeft(2,'0')}';}
String _safe(String value)=>value.replaceAll(RegExp(r'[/\\:*?"<>|]'),'_').trim().isEmpty?'MUSE':value.replaceAll(RegExp(r'[/\\:*?"<>|]'),'_').trim();
class MuseMedia{
  static const channel=MethodChannel('muse/media');
  static Future<Map<String,dynamic>> info(File file)async=>Map<String,dynamic>.from((await channel.invokeMapMethod<String,dynamic>('audioInfo',{'path':file.path}))!);
  static Future<String?> pickCover(String id)async{
    final x=await ImagePicker().pickImage(source:ImageSource.gallery,maxWidth:1600,maxHeight:1600,imageQuality:90);
    if(x==null)return null;
    final dir=await getApplicationDocumentsDirectory();
    final folder=Directory('${dir.path}/muse_covers');await folder.create(recursive:true);
    final name=_safe(id)+'_'+DateTime.now().millisecondsSinceEpoch.toString()+'.jpg';
    return (await File(x.path).copy('${folder.path}/$name')).path;
  }
  static Future<File> capture(GlobalKey key,String name,{double pixelRatio=3})async{
    final boundary=key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if(boundary==null)throw StateError('画面尚未准备就绪');
    final image=await boundary.toImage(pixelRatio:pixelRatio);
    try{final bytes=await image.toByteData(format:ui.ImageByteFormat.png);if(bytes==null)throw StateError('无法生成图片');
      final dir=await getTemporaryDirectory();return File('${dir.path}/${_safe(name)}_${DateTime.now().millisecondsSinceEpoch}.png').writeAsBytes(bytes.buffer.asUint8List());
    }finally{image.dispose();}
  }
  static Future<void> share(BuildContext context,File file,{String? name,String? mime})async{
    final box=context.findRenderObject() as RenderBox?;
    final origin=box!=null&&box.hasSize?box.localToGlobal(Offset.zero)&box.size:null;
    await Share.shareXFiles([XFile(file.path,name:name,mimeType:mime)],sharePositionOrigin:origin);
  }
}
class ShareVideoPage extends StatefulWidget{
  final Map<String,dynamic> work;
  final File file;
  final Widget cover;
  final Future<void> Function(double,double) previewClip;
  final Future<void> Function() stopPreview;
  final Stream<Duration>? positions;
  final Future<File> Function(GlobalKey,File,double,double)? renderVideo;
  final Future<void> Function(BuildContext,File)? shareVideo;
  const ShareVideoPage({super.key,required this.work,required this.file,required this.cover,required this.previewClip,required this.stopPreview,this.positions,this.renderVideo,this.shareVideo});
  @override State<ShareVideoPage> createState()=>_ShareVideoState();
}
class _ShareVideoState extends State<ShareVideoPage>{
  final posterKey=GlobalKey();
  final scroll=ScrollController();
  List<double> samples=[];
  double total=0,start=0,clip=30;
  bool busy=false,loading=true,author=true,lyrics=false,cleanPoster=false,previewing=false;
  int theme=0;
  String? error,customPath;
  File? generatedVideo;
  bool sharing=false;
  Timer? previewTimer;
  String get title=>widget.work['name'].toString();
  String get creator=>(widget.work['author']??'').toString();
  bool get hasTimedLyrics=>false;
  double get length=>math.min(clip,total);
  @override void initState(){super.initState();load();}
  Future<void> load()async{
    try{final info=await MuseMedia.info(widget.file);if(!mounted)return;
      setState((){total=(info['duration'] as num).toDouble();clip=math.min(30,total);samples=(info['samples'] as List).map((v)=>(v as num).toDouble()).toList();loading=false;error=null;});}
    catch(e){if(mounted)setState((){loading=false;error=e.toString();});}
  }
  Future<void> stop()async{previewTimer?.cancel();if(mounted)setState(()=>previewing=false);await widget.stopPreview();}
  Future<void> play()async{
    if(previewing){await stop();return;}
    if(length<=0)return;
    setState(()=>previewing=true);
    try{await widget.previewClip(start,length);if(!mounted||!previewing){await widget.stopPreview();return;}previewTimer=Timer(Duration(milliseconds:(length*1000).round()),()=>unawaited(stop()));}
    catch(e){if(mounted)setState((){previewing=false;error=e.toString();});}
  }
  Future<File> renderVideo(GlobalKey key,File source,double from,double seconds)async{
    File? poster;
    try{
      await WidgetsBinding.instance.endOfFrame;
      poster=await MuseMedia.capture(key,'poster',pixelRatio:3);
      final path=await MuseMedia.channel.invokeMethod<String>('renderVideo',{'path':source.path,'poster':poster.path,'start':from,'duration':seconds});
      if(path==null||path.isEmpty)throw StateError('没有返回视频文件');
      final file=File(path);
      if(!await file.exists()||await file.length()==0)throw StateError('生成的视频文件不可用');
      return file;
    }finally{
      if(poster!=null){try{await poster.delete();}catch(_){}}
    }
  }
  Future<void> generate()async{
    if(busy||sharing||loading||length<=0)return;
    setState((){busy=true;error=null;generatedVideo=null;});
    try{
      await stop();if(!mounted)return;
      setState(()=>cleanPoster=true);
      if(scroll.hasClients)scroll.jumpTo(0);
      final file=await (widget.renderVideo??renderVideo)(posterKey,widget.file,start,length);
      if(mounted)setState(()=>generatedVideo=file);
    }catch(e){if(mounted)setState(()=>error=friendlyCreationError(e,fallback:'这次视频没有制作完成，请再试一次。'));}
    finally{
      if(mounted){
        setState((){busy=false;cleanPoster=false;});
        WidgetsBinding.instance.addPostFrameCallback((_){
          if(mounted&&scroll.hasClients&&!busy)scroll.jumpTo(scroll.position.maxScrollExtent);
        });
      }
    }
  }
  Future<void> shareGenerated()async{
    final file=generatedVideo;
    if(file==null||busy||sharing)return;
    setState((){sharing=true;error=null;});
    try{
      if(widget.shareVideo!=null){await widget.shareVideo!(context,file);}
      else{await MuseMedia.share(context,file,name:_safe(title)+'.mp4',mime:'video/mp4').timeout(const Duration(minutes:2));}
    }catch(e){if(mounted)setState(()=>error='视频已生成，分享未完成，可以再次分享。');}
    finally{if(mounted)setState(()=>sharing=false);}
  }
  void invalidateVideo(){generatedVideo=null;error=null;}
  Future<void> chooseClip()async{
    if(busy||loading||total<=0)return;
    await stop();if(!mounted)return;
    final chosen=await Navigator.push<(double,double)>(context,MaterialPageRoute(builder:(c)=>_ClipSelectionPage(
      title:title,total:total,samples:samples,start:start,length:length,previewClip:widget.previewClip,stopPreview:widget.stopPreview)));
    if(chosen!=null&&mounted)setState((){if(start!=chosen.$1||clip!=chosen.$2)invalidateVideo();start=chosen.$1;clip=chosen.$2;});
  }
  @override void dispose(){previewTimer?.cancel();scroll.dispose();if(previewing)unawaited(widget.stopPreview());super.dispose();}
  Widget rowCard(Widget child)=>Container(padding:const EdgeInsets.symmetric(horizontal:14,vertical:4),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(18)),foregroundDecoration:BoxDecoration(borderRadius:BorderRadius.circular(18),border:Border.all(color:const Color(0xffeee9f4),width:.65)),child:child);
  Widget option(String label,Widget trailing,{String? detail,VoidCallback? tap})=>InkWell(
    onTap:tap,child:Padding(padding:const EdgeInsets.symmetric(vertical:15),child:Row(children:[
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(label,style:TextStyle(color:tap==null&&detail!=null?_subtle:_heading,fontSize:16)),
        if(detail!=null)...[const SizedBox(height:5),Text(detail,style:const TextStyle(fontSize:11,color:_subtle))]
      ])),const SizedBox(width:8),trailing
    ])));
  Widget poster(){
    return Center(child:LayoutBuilder(builder:(c,box){
      final w=math.min(box.maxWidth*.75,246.0);
      return DecoratedBox(decoration:BoxDecoration(borderRadius:BorderRadius.circular(14),boxShadow:const [BoxShadow(color:Color(0x223b246a),blurRadius:16,offset:Offset(0,7))]),child:ClipRRect(borderRadius:BorderRadius.circular(14),child:RepaintBoundary(key:posterKey,child:SizedBox(width:w,height:w*16/9,child:Stack(fit:StackFit.expand,children:[
        CustomPaint(painter:_PosterArt(theme)),
        if(customPath!=null&&theme==3)Image.file(File(customPath!),fit:BoxFit.cover),
        if(customPath!=null&&theme==3)const ColoredBox(color:Color(0x55000000)),
        Padding(padding:const EdgeInsets.fromLTRB(14,24,14,13),child:Column(children:[
          const Text('MUSE ORIGINAL',style:TextStyle(color:Color(0xffe6d8ef),letterSpacing:3,fontSize:9)),const SizedBox(height:18),
          Text(title,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.white,fontSize:21,letterSpacing:2,fontWeight:FontWeight.w400)),
          if(author&&creator.isNotEmpty)...[const SizedBox(height:8),Text('词曲创作 · '+creator,textAlign:TextAlign.center,style:const TextStyle(color:Color(0xffded0e5),fontSize:11))],
          const Spacer(),
          if(!cleanPoster)...[
            if(samples.isNotEmpty)SizedBox(height:30,width:double.infinity,child:CustomPaint(painter:_WavePaint(samples,start:0,end:1,color:const Color(0xffe1cdef)))),
            const SizedBox(height:8),
            StreamBuilder<Duration>(stream:widget.positions,builder:(c,s){
              final pos=previewing&&s.data!=null?s.data!.inMilliseconds/1000:start;
              return Text(_clock(pos.clamp(start,start+length).toDouble())+' / '+_clock(total),style:const TextStyle(color:Color(0xffd7cbe1),fontSize:9));
            })
          ]else const SizedBox(height:48),
          const SizedBox(height:13),
          const Text('MUSE',style:TextStyle(color:Color(0xfff3e9fc),letterSpacing:3,fontSize:12)),
          const SizedBox(height:3),const Text('AI 辅助创作',style:TextStyle(color:Color(0xffb8a9c7),fontSize:7))
        ]))
      ])))));
    }));
  }
  void requestClose(){
    if(busy){final messenger=ScaffoldMessenger.of(context);messenger.hideCurrentSnackBar();messenger.showSnackBar(const SnackBar(content:Text('正在制作音乐视频，完成后即可返回。')));return;}
    Navigator.pop(context);
  }
  @override Widget build(BuildContext context)=>PopScope(canPop:!busy,onPopInvokedWithResult:(didPop,_){if(!didPop&&busy)requestClose();},child:Scaffold(backgroundColor:_pale,appBar:AppBar(
    backgroundColor:_pale,surfaceTintColor:Colors.transparent,centerTitle:true,
    leading:IconButton(tooltip:'返回',onPressed:requestClose,icon:const Icon(Icons.arrow_back_ios_new,color:_purple,size:19)),
    title:const Text('分享作品',style:TextStyle(color:_heading,fontSize:19,fontWeight:FontWeight.w500)),
    actions:[TextButton(onPressed:busy||loading||length<=0?null:play,child:Text(previewing?'停止':'预览',style:const TextStyle(color:_muted,fontSize:14)))]),
    body:SafeArea(child:SingleChildScrollView(controller:scroll,padding:const EdgeInsets.fromLTRB(20,16,20,24),child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      poster(),
      const SizedBox(height:22),const Row(children:[Expanded(child:Text('视频风格',style:TextStyle(fontSize:16,color:_heading,fontWeight:FontWeight.w500))),Text('9:16 竖屏',style:TextStyle(color:_subtle,fontSize:13))]),const SizedBox(height:12),
      Row(children:[for(var i=0;i<4;i++)Expanded(child:Padding(padding:EdgeInsets.only(right:i==3?0:8),child:InkWell(onTap:busy?null:()async{
        if(i==3){final x=await ImagePicker().pickImage(source:ImageSource.gallery,maxWidth:1600,maxHeight:1600);if(x==null||!mounted)return;setState((){customPath=x.path;invalidateVideo();});}
        if(mounted)setState((){if(theme!=i)invalidateVideo();theme=i;});
      },child:Column(children:[AspectRatio(aspectRatio:1,child:Container(decoration:BoxDecoration(color:[const Color(0xff655575),const Color(0xff393039),const Color(0xff527062),const Color(0xffede5f7)][i],borderRadius:BorderRadius.circular(12),border:Border.all(color:theme==i?const Color(0xffa782e5):Colors.transparent,width:2)),alignment:Alignment.center,child:Icon([Icons.nights_stay_outlined,Icons.album_outlined,Icons.landscape_outlined,Icons.add_photo_alternate_outlined][i],color:i==3?_purple:Colors.white,size:26))),const SizedBox(height:6),Text(['梦幻','极简','自然','自定义'][i],style:TextStyle(color:theme==i?_purple:_muted,fontSize:13))]))))]),
      const SizedBox(height:16),rowCard(Column(children:[
        option('显示动态歌词',const Icon(Icons.radio_button_unchecked,color:_subtle,size:23),detail:'这首歌暂不支持歌词跟随音乐显示'),
        const Divider(height:1,thickness:.7,color:Color(0xffeee8f3)),
        option('显示创作者署名',Icon(author?Icons.check_circle:Icons.radio_button_unchecked,color:author?_purple:_subtle,size:23),tap:busy?null:()=>setState((){author=!author;invalidateVideo();})),
        const Divider(height:1,thickness:.7,color:Color(0xffeee8f3)),
        option('选择分享片段',Row(mainAxisSize:MainAxisSize.min,children:[
          Text(loading?'读取中':total<=0?'不可用':length>=total?'完整版':'${length.round()} 秒',style:const TextStyle(color:_muted,fontSize:15)),const SizedBox(width:5),const Icon(Icons.chevron_right,color:_subtle,size:18)
        ]),tap:busy||loading||total<=0?null:chooseClip)
      ])),
      const SizedBox(height:14),
      if(error!=null)Padding(padding:const EdgeInsets.only(bottom:12),child:SelectableText(error!,style:const TextStyle(color:_muted,fontSize:12))),
      if(generatedVideo!=null&&!busy)...[
        const Row(mainAxisAlignment:MainAxisAlignment.center,children:[
          Icon(Icons.check_circle_outline,color:_purple,size:17),SizedBox(width:6),
          Text('音乐视频已生成',style:TextStyle(color:_muted,fontSize:14))
        ]),
        const SizedBox(height:12),
        _mediaPrimary('分享音乐视频',Icons.share_outlined,sharing?null:shareGenerated),
        Center(child:TextButton(onPressed:sharing?null:generate,child:const Text('重新生成',style:TextStyle(color:_muted,fontSize:14))))
      ]else _mediaPrimary(busy?'正在生成音乐视频…':'生成音乐视频',Icons.movie_creation_outlined,busy||sharing||loading||total<=0?null:generate),
    ])))));
}
Widget _mediaPrimary(String label,IconData icon,VoidCallback? action)=>SizedBox(width:double.infinity,height:54,child:FilledButton.icon(
  style:FilledButton.styleFrom(backgroundColor:_purple,foregroundColor:Colors.white,disabledBackgroundColor:const Color(0xffe6deef),disabledForegroundColor:const Color(0xff9585ad),elevation:0,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))),
  onPressed:action,icon:Icon(icon,size:19),label:Text(label,style:const TextStyle(fontSize:16,fontWeight:FontWeight.w500))));
class _ClipSelectionPage extends StatefulWidget{
  final String title;
  final double total,start,length;
  final List<double> samples;
  final Future<void> Function(double,double) previewClip;
  final Future<void> Function() stopPreview;
  const _ClipSelectionPage({required this.title,required this.total,required this.start,required this.length,required this.samples,required this.previewClip,required this.stopPreview});
  @override State<_ClipSelectionPage> createState()=>_ClipSelectionPageState();
}
class _ClipSelectionPageState extends State<_ClipSelectionPage>{
  late double start=widget.start,length=widget.length;
  bool playing=false;
  Timer? timer;
  String? error;
  double get maxStart=>math.max(0.0,widget.total-length);
  Future<void> stop()async{
    timer?.cancel();timer=null;
    if(mounted)setState(()=>playing=false);
    await widget.stopPreview();
  }
  Future<void> preview()async{
    if(playing){await stop();return;}
    if(length<=0)return;
    setState((){playing=true;error=null;});
    try{
      await widget.previewClip(start,length);
      if(!mounted||!playing){await widget.stopPreview();return;}
      timer=Timer(Duration(milliseconds:(length*1000).round()),()=>unawaited(stop()));
    }catch(e){if(mounted)setState((){playing=false;error=friendlyCreationError(e,fallback:'暂时无法试听这个片段，请重试。');});}
  }
  void change(double value){if(playing)return;setState(()=>start=value.clamp(0,maxStart).toDouble());}
  @override void dispose(){timer?.cancel();if(playing)unawaited(widget.stopPreview());super.dispose();}
  @override Widget build(BuildContext context)=>Scaffold(backgroundColor:_pale,
    appBar:AppBar(backgroundColor:_pale,surfaceTintColor:Colors.transparent,centerTitle:true,leading:IconButton(tooltip:'返回分享',onPressed:()=>Navigator.pop(context),icon:const Icon(Icons.arrow_back_ios_new,color:_purple,size:19)),title:const Text('选择精彩片段',style:TextStyle(color:_heading,fontSize:19,fontWeight:FontWeight.w500))),
    body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(20,18,20,24),children:[
      Text(widget.title,textAlign:TextAlign.center,style:const TextStyle(fontSize:16,color:_muted)),
      const SizedBox(height:10),Text(_clock(start)+' — '+_clock(start+length),textAlign:TextAlign.center,style:const TextStyle(color:_purple,fontSize:29,fontWeight:FontWeight.w600,fontFeatures:[ui.FontFeature.tabularFigures()])),
      const SizedBox(height:24),
      LayoutBuilder(builder:(c,box)=>GestureDetector(onHorizontalDragUpdate:playing?null:(d)=>change(start+d.delta.dx/box.maxWidth*widget.total),
        onTapDown:playing?null:(d)=>change(d.localPosition.dx/box.maxWidth*widget.total-length/2),child:Container(height:76,
          decoration:BoxDecoration(color:const Color(0xffede5f7),borderRadius:BorderRadius.circular(10)),
          child:CustomPaint(painter:_ClipWaveArt(widget.samples,start/widget.total,(start+length)/widget.total),size:const Size(double.infinity,76))))),
      const SizedBox(height:18),
      SliderTheme(data:SliderTheme.of(context).copyWith(activeTrackColor:_purple,inactiveTrackColor:const Color(0xffe2d9ed),trackHeight:5,thumbColor:Colors.white,thumbShape:const RoundSliderThumbShape(enabledThumbRadius:11)),child:Slider(value:start,max:math.max(.01,maxStart),onChanged:playing||maxStart<=0?null:change)),
      Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[const Text('00:00',style:TextStyle(color:_subtle,fontSize:13)),Text(_clock(widget.total),style:const TextStyle(color:_subtle,fontSize:13))]),
      const SizedBox(height:20),
      Row(children:[for(final choice in [(15.0,'15 秒'),(30.0,'30 秒'),(60.0,'60 秒'),(widget.total,'完整版')])Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:2),child:TextButton(
        style:TextButton.styleFrom(backgroundColor:(length==choice.$1)?_purple:const Color(0xffede5f7),foregroundColor:(length==choice.$1)?Colors.white:_muted,padding:const EdgeInsets.symmetric(horizontal:2,vertical:10)),
        onPressed:playing||choice.$1>widget.total?null:()=>setState((){length=choice.$1;start=start.clamp(0,maxStart).toDouble();}),child:Text(choice.$2,style:const TextStyle(fontSize:13)))))]),
      const SizedBox(height:15),Center(child:IconButton(tooltip:'试听片段',onPressed:preview,icon:Icon(playing?Icons.pause_circle:Icons.play_circle,color:_purple,size:34))),
      if(error!=null)Text(error!,textAlign:TextAlign.center,style:const TextStyle(color:_muted,fontSize:12)),
      const SizedBox(height:18),_mediaPrimary('确定片段',Icons.check,()async{await stop();if(mounted)Navigator.pop(context,(start,length));})
    ])));
}
class _ClipWaveArt extends CustomPainter{
  final List<double> samples;final double start,end;
  const _ClipWaveArt(this.samples,this.start,this.end);
  @override void paint(Canvas canvas,Size size){
    final x=start*size.width,y=end*size.width;
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTRB(x,0,y,size.height),const Radius.circular(5)),Paint()..color=const Color(0xffcdb6eb).withValues(alpha:.62));
    _WavePaint(samples,start:start,end:end,color:_purple).paint(canvas,size);
    final p=Paint()..color=_purple..strokeWidth=4..strokeCap=StrokeCap.round;
    canvas.drawLine(Offset(x,0),Offset(x,size.height),p);
    canvas.drawLine(Offset(y,0),Offset(y,size.height),p);
  }
  @override bool shouldRepaint(covariant _ClipWaveArt old)=>old.start!=start||old.end!=end||old.samples!=samples;
}
class _PosterArt extends CustomPainter{
  final int theme;
  const _PosterArt(this.theme);
  @override void paint(Canvas canvas,Size s){
    final colors=theme==1?[const Color(0xff282328),const Color(0xff62535c),const Color(0xff211d24)]:theme==2?[const Color(0xff293c36),const Color(0xff637d6f),const Color(0xff253b32)]:[const Color(0xff211d35),const Color(0xff726787),const Color(0xff242234)];
    canvas.drawRect(Offset.zero&s,Paint()..shader=LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:colors).createShader(Offset.zero&s));
    if(theme==1)return;
    final w=s.width,h=s.height;
    canvas.drawCircle(Offset(w*.73,h*.29),w*.12,Paint()..color=const Color(0xffead8c7));
    canvas.drawPath(Path()..moveTo(0,h*.40)..lineTo(w*.15,h*.34)..lineTo(w*.30,h*.39)..lineTo(w*.44,h*.33)..lineTo(w*.64,h*.4)..lineTo(w*.85,h*.35)..lineTo(w,h*.38)..lineTo(w,h)..lineTo(0,h)..close(),Paint()..color=const Color(0xff323347).withValues(alpha:.55));
    if(theme==0){for(var i=0;i<36;i++){final x=w*((i*37)%100)/100,y=h*(.42+i*.014);canvas.drawLine(Offset(x,y),Offset(math.min(w,x+w*.16),y),Paint()..color=const Color(0xffdfcddb).withValues(alpha:.15)..strokeWidth=.6);}}
  }
  @override bool shouldRepaint(covariant _PosterArt old)=>old.theme!=theme;
}
class _WavePaint extends CustomPainter{
  final List<double> samples;final double start,end;final Color color;
  const _WavePaint(this.samples,{required this.start,required this.end,required this.color});
  @override void paint(Canvas canvas,Size size){
    if(samples.isEmpty)return;
    final n=math.max(12,(size.width/3).floor());
    for(var i=0;i<n;i++){final frac=i/n,idx=math.min(samples.length-1,(frac*samples.length).floor()),amp=samples[idx].clamp(0,1).toDouble();
      final h=math.max(2.0,amp*size.height*.9),x=(i+.5)*size.width/n;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center:Offset(x,size.height/2),width:math.max(1,size.width/n-1.1),height:h),const Radius.circular(2)),Paint()..color=frac>=start&&frac<=end?color:color.withValues(alpha:.22));}
  }
  @override bool shouldRepaint(covariant _WavePaint old)=>old.samples!=samples||old.start!=start||old.end!=end||old.color!=color;
}
class ExportPage extends StatefulWidget{
  final Map<String,dynamic> work;final File file;final Widget cover;
  final Future<(File,String)> Function(String)? prepareExport;
  final Future<void> Function(BuildContext,File,String)? shareExport;
  const ExportPage({super.key,required this.work,required this.file,required this.cover,this.prepareExport,this.shareExport});
  @override State<ExportPage> createState()=>_ExportPageState();
}
class _ExportPageState extends State<ExportPage>{
  bool busy=false,sharing=false;
  File? prepared;
  String? preparedName,error,activeKind;
  Future<File> coverFile()async{
    final path=widget.work['cover']?.toString();
    if(path!=null&&path.isNotEmpty){try{await precacheImage(FileImage(File(path)),context);}catch(_){}}
    if(!mounted)throw StateError('导出页面已关闭');
    final result=await showDialog<File>(context:context,barrierDismissible:false,builder:(c)=>_CoverCaptureDialog(cover:widget.cover,name:name));
    if(result==null)throw StateError('未能生成封面');
    return result;
  }
  String get name=>_safe(widget.work['name'].toString());
  Future<(File,String)> prepare(String kind)async{
      final dir=await getTemporaryDirectory();final stamp=DateTime.now().millisecondsSinceEpoch.toString();
      final ext=widget.file.path.toLowerCase().endsWith('.mp3')?'mp3':'wav';
      File out;String suffix;
      if(kind=='audio'){out=widget.file;suffix=ext;}
      else if(kind=='wav'){if(ext=='wav'){out=widget.file;}else{final dest=await MuseMedia.channel.invokeMethod<String>('exportWav',{'path':widget.file.path});if(dest==null)throw StateError('无法生成 WAV');out=File(dest);}suffix='wav';}
      else if(kind=='lyrics'){out=await File('${dir.path}/${name}_$stamp.txt').writeAsString(widget.work['lyrics']?.toString()??'');suffix='txt';}
      else if(kind=='cover'){out=await coverFile();suffix='png';}
      else{
        final png=await coverFile();
        final audio=await widget.file.readAsBytes(),picture=await png.readAsBytes();
        final lyricBytes=utf8.encode(widget.work['lyrics']?.toString()??'');
        final meta=utf8.encode(const JsonEncoder.withIndent('  ').convert(Map<String,dynamic>.from(widget.work)..remove('file')..remove('cover')));
        final archive=Archive()..addFile(ArchiveFile('$name.$ext',audio.length,audio))..addFile(ArchiveFile('歌词.txt',lyricBytes.length,lyricBytes))..addFile(ArchiveFile('封面.png',picture.length,picture))..addFile(ArchiveFile('创作信息.json',meta.length,meta));
        final bytes=ZipEncoder().encode(archive);if(bytes==null)throw StateError('无法创建作品包');
        out=await File('${dir.path}/${name}_$stamp.zip').writeAsBytes(bytes);suffix='zip';
      }
      if(!await out.exists()||await out.length()==0)throw StateError('导出文件为空或不存在');
      return (out,'$name.$suffix');
  }
  Future<void> export(String kind)async{
    if(busy||sharing)return;
    setState((){busy=true;activeKind=kind;prepared=null;preparedName=null;error=null;});
    try{
      final result=await (widget.prepareExport??prepare)(kind);
      if(mounted)setState((){prepared=result.$1;preparedName=result.$2;});
    }catch(e){if(mounted)setState(()=>error=friendlyCreationError(e,fallback:'文件未能导出，请再试一次。'));}
    finally{if(mounted)setState(()=>busy=false);}
  }
  Future<void> sharePrepared()async{
    final file=prepared,filename=preparedName;
    if(file==null||filename==null||busy||sharing)return;
    setState((){sharing=true;error=null;});
    try{
      if(widget.shareExport!=null){await widget.shareExport!(context,file,filename);}
      else{await MuseMedia.share(context,file,name:filename).timeout(const Duration(minutes:2));}
    }catch(e){if(mounted)setState(()=>error='文件已准备好，分享未完成，可以再次分享。');}
    finally{if(mounted)setState(()=>sharing=false);}
  }
  void requestClose(){
    if(busy){final messenger=ScaffoldMessenger.of(context);messenger.hideCurrentSnackBar();messenger.showSnackBar(const SnackBar(content:Text('正在准备文件，完成后即可关闭。')));return;}
    Navigator.pop(context);
  }
  @override Widget build(BuildContext context){
    final mp3=widget.file.path.toLowerCase().endsWith('.mp3');
    final duration=widget.work['duration'];
    final draft=widget.work['draft'];
    final style=draft is Map?displayStyle((draft['template_name']??draft['style']??'').toString()):'';
    final meta=[if(duration is num)_clock(duration.toDouble()),if(style.isNotEmpty)style].join(' · ');
    return PopScope(canPop:!busy,onPopInvokedWithResult:(didPop,_){if(!didPop&&busy)requestClose();},child:Scaffold(backgroundColor:_pale,appBar:AppBar(backgroundColor:_pale,surfaceTintColor:Colors.transparent,automaticallyImplyLeading:false,centerTitle:true,title:const Text('导出作品',style:TextStyle(fontSize:19,color:_heading,fontWeight:FontWeight.w500)),actions:[IconButton(tooltip:'关闭导出',onPressed:requestClose,icon:const Icon(Icons.close,color:_subtle,size:20))]),
      body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(20,22,20,24),children:[
        Text(widget.work['name'].toString(),textAlign:TextAlign.center,style:const TextStyle(fontSize:23,height:1.25,color:_heading,fontWeight:FontWeight.w600)),
        const SizedBox(height:8),if(meta.isNotEmpty)Text(meta,textAlign:TextAlign.center,style:const TextStyle(color:_muted,fontSize:14)),
        const SizedBox(height:24),
        for(final item in [('MP3 音频',mp3?'日常分享、播放及收藏':'这首歌暂时只能导出 WAV 音频',Icons.music_note_outlined,'audio',mp3),('WAV 音频','保留原始音质，适合收藏',Icons.graphic_eq,'wav',true),('歌词文件','单独保存完整歌词',Icons.description_outlined,'lyrics',true),('歌曲封面','用于音乐发布或个人收藏',Icons.image_outlined,'cover',true)])
          Padding(padding:const EdgeInsets.only(bottom:12),child:Material(color:Colors.white,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18),side:const BorderSide(color:Color(0xffeee9f4),width:.65)),clipBehavior:Clip.antiAlias,child:InkWell(
            borderRadius:BorderRadius.circular(18),onTap:busy||sharing||!item.$5?null:()=>export(item.$4),
            child:Padding(padding:const EdgeInsets.symmetric(horizontal:12,vertical:14),child:Row(children:[
              Container(width:46,height:46,alignment:Alignment.center,decoration:BoxDecoration(color:const Color(0xffede5f7),borderRadius:BorderRadius.circular(13)),child:Icon(item.$3,color:item.$5?_purple:_subtle,size:23)),
              const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(item.$1,style:TextStyle(color:item.$5?_heading:_subtle,fontSize:16,fontWeight:FontWeight.w500)),const SizedBox(height:5),
                Text(item.$2,style:const TextStyle(color:_muted,fontSize:12,height:1.4))
              ])),const SizedBox(width:6),if(busy&&activeKind==item.$4)const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2,color:_purple))else Icon(Icons.download_outlined,color:item.$5?_purple:_subtle,size:19)
            ]))))),
        _mediaPrimary(busy&&activeKind=='zip'?'正在导出…':'导出完整作品包',Icons.inventory_2_outlined,busy||sharing?null:()=>export('zip')),
        if(prepared!=null&&!busy)...[
          const SizedBox(height:14),const Row(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(Icons.check_circle_outline,color:_purple,size:18),SizedBox(width:6),Text('文件已准备好',style:TextStyle(color:_muted,fontSize:14))]),
          const SizedBox(height:6),Text(preparedName??'',textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:_subtle,fontSize:12)),
          const SizedBox(height:10),_mediaPrimary('保存或分享文件',Icons.share_outlined,sharing?null:sharePrepared),
        ],
        if(error!=null)Padding(padding:const EdgeInsets.only(top:12),child:SelectableText(error!,style:const TextStyle(color:_muted,fontSize:12))),
        const SizedBox(height:12),const Text('一并保存音乐、歌词、封面和创作内容',textAlign:TextAlign.center,style:TextStyle(color:_subtle,fontSize:12))
      ]))));
  }
}
class _CoverCaptureDialog extends StatefulWidget{
  final Widget cover;final String name;
  const _CoverCaptureDialog({required this.cover,required this.name});
  @override State<_CoverCaptureDialog> createState()=>_CoverCaptureDialogState();
}
class _CoverCaptureDialogState extends State<_CoverCaptureDialog>{
  final key=GlobalKey();
  String? error;
  @override void initState(){super.initState();WidgetsBinding.instance.addPostFrameCallback((_)=>unawaited(save()));}
  Future<void> save()async{
    try{
      await WidgetsBinding.instance.endOfFrame;
      if(!mounted)return;
      final result=await MuseMedia.capture(key,widget.name);
      if(mounted)Navigator.pop(context,result);
    }catch(e){if(mounted)setState(()=>error=friendlyCreationError(e,fallback:'封面未能保存，请再试一次。'));}
  }
  @override Widget build(BuildContext context)=>AlertDialog(
    title:Text(error==null?'正在准备封面':'封面导出失败'),
    content:Column(mainAxisSize:MainAxisSize.min,children:[
      RepaintBoundary(key:key,child:SizedBox(width:190,height:190,child:widget.cover)),
      const SizedBox(height:14),if(error==null)...[const CircularProgressIndicator(color:_purple),const SizedBox(height:10),const Text('正在为你的作品准备封面。',textAlign:TextAlign.center,style:TextStyle(color:_muted,fontSize:13))]else Text(error!,textAlign:TextAlign.center)
    ]),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:Text(error==null?'取消':'关闭'))]);
}
