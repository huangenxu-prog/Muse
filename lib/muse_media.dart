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

const _purple=Color(0xff7546cb),_pale=Color(0xfff7f4fc),_heading=Color(0xff40236f),_muted=Color(0xff8063a8),_subtle=Color(0xff9686aa);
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
  const ShareVideoPage({super.key,required this.work,required this.file,required this.cover,required this.previewClip,required this.stopPreview});
  @override State<ShareVideoPage> createState()=>_ShareVideoState();
}
class _ShareVideoState extends State<ShareVideoPage>{
  final posterKey=GlobalKey();
  List<double> samples=[];
  double total=0,start=0,clip=30;
  bool busy=false,loading=true,author=true,lyrics=false,cleanPoster=false,previewing=false;
  int theme=0;
  String? error,customPath;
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
    try{await widget.previewClip(start,length);if(!mounted||!previewing)return;previewTimer=Timer(Duration(milliseconds:(length*1000).round()),()=>unawaited(stop()));}
    catch(e){if(mounted)setState((){previewing=false;error=e.toString();});}
  }
  Future<void> generate()async{
    if(busy||loading||length<=0)return;
    await stop();if(!mounted)return;
    setState((){busy=true;cleanPoster=true;error=null;});
    File? poster;
    try{
      await WidgetsBinding.instance.endOfFrame;
      poster=await MuseMedia.capture(posterKey,'poster',pixelRatio:3);
      final path=await MuseMedia.channel.invokeMethod<String>('renderVideo',{'path':widget.file.path,'poster':poster.path,'start':start,'duration':length});
      if(path==null)throw StateError('没有返回视频文件');
      if(mounted)await MuseMedia.share(context,File(path),name:_safe(title)+'.mp4',mime:'video/mp4');
    }catch(e){if(mounted)setState(()=>error=e.toString());}
    finally{if(poster!=null){try{await poster.delete();}catch(_){}}if(mounted)setState((){busy=false;cleanPoster=false;});}
  }
  @override void dispose(){previewTimer?.cancel();if(previewing)unawaited(widget.stopPreview());super.dispose();}
  Widget rowCard(Widget child)=>Container(padding:const EdgeInsets.all(14),decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(16)),child:child);
  @override Widget build(BuildContext context)=>Scaffold(backgroundColor:_pale,appBar:AppBar(backgroundColor:_pale,title:const Text('分享作品'),centerTitle:true),body:SafeArea(child:ListView(padding:const EdgeInsets.all(20),children:[
    Center(child:RepaintBoundary(key:posterKey,child:SizedBox(width:230,height:230*16/9,child:Stack(fit:StackFit.expand,children:[
      CustomPaint(painter:_PosterArt(theme)),
      if(customPath!=null&&theme==3)Image.file(File(customPath!),fit:BoxFit.cover),
      if(customPath!=null&&theme==3)const ColoredBox(color:Color(0x55000000)),
      Padding(padding:const EdgeInsets.fromLTRB(18,27,18,14),child:Column(children:[
        const Text('MUSE ORIGINAL',style:TextStyle(color:Color(0xffe6d8ef),letterSpacing:3,fontSize:10)),const SizedBox(height:20),
        Text(title,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.white,fontSize:23,letterSpacing:2,fontWeight:FontWeight.w500)),
        if(author&&creator.isNotEmpty)...[const SizedBox(height:7),Text('创作者 · '+creator,style:const TextStyle(color:Color(0xffded0e5),fontSize:11))],
        const Spacer(),if(!cleanPoster&&samples.isNotEmpty)SizedBox(height:32,child:CustomPaint(painter:_WavePaint(samples,start:0,end:1,color:const Color(0xffe1cdef)),size:const Size(double.infinity,32))),
        if(!cleanPoster)Text(_clock(start)+' / '+_clock(total),style:const TextStyle(color:Color(0xffd7cbe1),fontSize:9)),
        if(cleanPoster)const SizedBox(height:45),const SizedBox(height:19),
        const Text('MUSE',style:TextStyle(color:Color(0xfff3e9fc),letterSpacing:3,fontSize:13)),const SizedBox(height:3),const Text('AI 辅助创作',style:TextStyle(color:Color(0xffb8a9c7),fontSize:8))
      ]))
    ])))),
    const SizedBox(height:18),const Text('视频风格',style:TextStyle(fontSize:16,color:_heading,fontWeight:FontWeight.w600)),const SizedBox(height:10),
    Row(children:[for(var i=0;i<4;i++)Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:3),child:InkWell(onTap:busy?null:()async{
      if(i==3){final x=await ImagePicker().pickImage(source:ImageSource.gallery,maxWidth:1600,maxHeight:1600);if(x==null||!mounted)return;setState(()=>customPath=x.path);}
      if(mounted)setState(()=>theme=i);
    },child:Column(children:[Container(height:70,decoration:BoxDecoration(color:[const Color(0xff655575),const Color(0xff393039),const Color(0xff527062),const Color(0xffede5f7)][i],borderRadius:BorderRadius.circular(12),border:Border.all(color:theme==i?_purple:Colors.transparent,width:2)),alignment:Alignment.center,child:Icon([Icons.nights_stay_outlined,Icons.album_outlined,Icons.landscape_outlined,Icons.add_photo_alternate_outlined][i],color:i==3?_purple:Colors.white,size:28)),const SizedBox(height:6),Text(['梦幻','极简','自然','自定义'][i],style:TextStyle(color:theme==i?_purple:_muted,fontSize:12))]))))]),
    const SizedBox(height:18),rowCard(Column(children:[
      SwitchListTile(contentPadding:EdgeInsets.zero,value:lyrics,onChanged:null,title:const Text('显示动态歌词'),subtitle:const Text('此作品暂无逐句时间轴，暂不可用',style:TextStyle(fontSize:11,color:_subtle))),
      const Divider(height:1),SwitchListTile(contentPadding:EdgeInsets.zero,value:author,onChanged:busy?null:(v)=>setState(()=>author=v),title:const Text('显示创作者署名'))
    ])),const SizedBox(height:18),
    rowCard(Column(children:[
      const Text('选择精彩片段',style:TextStyle(fontSize:16,color:_heading,fontWeight:FontWeight.w600)),const SizedBox(height:8),
      if(loading)const CircularProgressIndicator()else if(total>0)...[
        Text(_clock(start)+' — '+_clock(start+length),style:const TextStyle(fontSize:22,color:_purple,fontWeight:FontWeight.w600)),
        const SizedBox(height:8),SizedBox(height:76,width:double.infinity,child:CustomPaint(painter:_WavePaint(samples,start:start/total,end:(start+length)/total,color:_purple))),
        Slider(value:start.clamp(0,math.max(0,total-length)).toDouble(),max:math.max(.01,total-length),onChanged:busy||previewing||total<=length?null:(v)=>setState(()=>start=v)),
        Wrap(spacing:6,children:[for(final v in [15.0,30.0,60.0,total].toSet())ChoiceChip(label:Text(v==total?'完整版':'${v.round()}秒'),selected:clip==v,onSelected:busy||previewing||v>total?null:(_)=>setState((){clip=v;start=math.min(start,total-length);}))]),
        IconButton(tooltip:'试听片段',onPressed:busy?null:play,icon:Icon(previewing?Icons.pause_circle:Icons.play_circle,color:_purple,size:42))
      ]else const Text('音频时长不可用')
    ])),const SizedBox(height:18),
    if(error!=null)Padding(padding:const EdgeInsets.only(bottom:12),child:SelectableText(error!,style:const TextStyle(color:_muted,fontSize:12))),
    SizedBox(height:50,child:FilledButton.icon(onPressed:busy||loading||total<=0?null:generate,icon:busy?const SizedBox(width:18,height:18,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.movie_creation_outlined),label:Text(busy?'正在生成音乐视频…':'生成音乐视频'))),
    const SizedBox(height:8),const Text('9:16 · 实际音频片段 · 真实音频波形',textAlign:TextAlign.center,style:TextStyle(fontSize:12,color:_subtle))
  ])));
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
  const ExportPage({super.key,required this.work,required this.file,required this.cover});
  @override State<ExportPage> createState()=>_ExportPageState();
}
class _ExportPageState extends State<ExportPage>{
  final coverKey=GlobalKey();bool busy=false;
  String get name=>_safe(widget.work['name'].toString());
  Future<void> export(String kind)async{
    if(busy)return;setState(()=>busy=true);
    try{
      final dir=await getTemporaryDirectory();final stamp=DateTime.now().millisecondsSinceEpoch.toString();
      final ext=widget.file.path.toLowerCase().endsWith('.mp3')?'mp3':'wav';
      File out;String suffix;
      if(kind=='audio'){out=widget.file;suffix=ext;}
      else if(kind=='wav'){if(ext=='wav'){out=widget.file;}else{final dest=await MuseMedia.channel.invokeMethod<String>('exportWav',{'path':widget.file.path});if(dest==null)throw StateError('无法生成 WAV');out=File(dest);}suffix='wav';}
      else if(kind=='lyrics'){out=await File('${dir.path}/${name}_$stamp.txt').writeAsString(widget.work['lyrics']?.toString()??'');suffix='txt';}
      else if(kind=='cover'){out=await MuseMedia.capture(coverKey,name);suffix='png';}
      else{
        final png=await MuseMedia.capture(coverKey,name);
        final audio=await widget.file.readAsBytes(),picture=await png.readAsBytes();
        final lyricBytes=utf8.encode(widget.work['lyrics']?.toString()??'');
        final meta=utf8.encode(const JsonEncoder.withIndent('  ').convert(Map<String,dynamic>.from(widget.work)..remove('file')..remove('cover')));
        final archive=Archive()..addFile(ArchiveFile('$name.$ext',audio.length,audio))..addFile(ArchiveFile('歌词.txt',lyricBytes.length,lyricBytes))..addFile(ArchiveFile('封面.png',picture.length,picture))..addFile(ArchiveFile('创作信息.json',meta.length,meta));
        final bytes=ZipEncoder().encode(archive);if(bytes==null)throw StateError('无法创建作品包');
        out=await File('${dir.path}/${name}_$stamp.zip').writeAsBytes(bytes);suffix='zip';
      }
      if(mounted)await MuseMedia.share(context,out,name:'$name.$suffix');
    }catch(e){if(mounted)ScaffoldMessenger.of(context).showSnackBar(SnackBar(content:Text('导出失败：$e')));}
    finally{if(mounted)setState(()=>busy=false);}
  }
  @override Widget build(BuildContext context){
    final mp3=widget.file.path.toLowerCase().endsWith('.mp3');
    return Scaffold(backgroundColor:_pale,appBar:AppBar(backgroundColor:_pale,title:const Text('导出作品'),centerTitle:true),body:SafeArea(child:ListView(padding:const EdgeInsets.all(20),children:[
      Center(child:RepaintBoundary(key:coverKey,child:SizedBox(width:130,height:130,child:widget.cover))),const SizedBox(height:12),Text(name,textAlign:TextAlign.center,style:const TextStyle(fontSize:24,color:_heading,fontWeight:FontWeight.w700)),const SizedBox(height:20),
      for(final item in [('MP3 音频',mp3?'原始 MP3 音频':'当前源文件为 WAV，暂未提供 MP3 编码',Icons.music_note,'audio',mp3),('WAV 音频','保留源音频质量',Icons.graphic_eq,'wav',true),('歌词文件','单独保存完整歌词',Icons.description_outlined,'lyrics',true),('歌曲封面','用于音乐发布或个人收藏',Icons.image_outlined,'cover',true)])
        Padding(padding:const EdgeInsets.only(bottom:10),child:Card(child:ListTile(leading:CircleAvatar(backgroundColor:const Color(0xffede5f7),child:Icon(item.$3,color:_purple)),title:Text(item.$1,style:const TextStyle(color:_heading,fontWeight:FontWeight.w600)),subtitle:Text(item.$2,style:const TextStyle(color:_muted,fontSize:12)),trailing:Icon(Icons.download_outlined,color:item.$5?_purple:_subtle),enabled:!busy&&item.$5,onTap:()=>export(item.$4)))),
      const SizedBox(height:12),SizedBox(height:50,child:FilledButton.icon(onPressed:busy?null:()=>export('zip'),icon:const Icon(Icons.archive_outlined),label:Text(busy?'正在导出…':'导出完整作品包'))),const SizedBox(height:10),const Text('音频、歌词、封面及创作信息',textAlign:TextAlign.center,style:TextStyle(color:_subtle,fontSize:12))
    ])));
  }
}
