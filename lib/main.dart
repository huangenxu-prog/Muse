import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ace_api.dart';

const purple = Color(0xff7546cb);
const pale = Color(0xfff7f4fc);
void main() => runApp(const MuseApp());
class MuseApp extends StatelessWidget {
  const MuseApp({super.key});
  @override Widget build(BuildContext context) => MaterialApp(
    title: 'MUSE', debugShowCheckedModeBanner: false,
    theme: ThemeData(useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: purple),
      scaffoldBackgroundColor: pale,
      inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: Colors.white,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none)),
      cardTheme: const CardThemeData(color: Colors.white, elevation: 0)),
    home: const Studio(),
  );
}
class Studio extends StatefulWidget {
  const Studio({super.key});
  @override State<Studio> createState() => _StudioState();
}
class _StudioState extends State<Studio> {
  final songName = TextEditingController();
  final prompt = TextEditingController(), lyrics = TextEditingController(),
    custom = TextEditingController(), address = TextEditingController(),
    token = TextEditingController();
  final storage = const FlutterSecureStorage();
  final player = AudioPlayer();
  SharedPreferences? prefs;
  Map<String,dynamic>? pending;
  bool ready = false;
  List<Map<String,dynamic>> works = [];
  int tab = 0, duration = 30;
  String style = '流行', voice = '自动', status = '', connection = '';
  String? playing;
  bool instrumental = false, autoLyrics = false, busy = false, checking = false, writingLyrics = false;
  @override void initState() { super.initState(); load(); }
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final key = await storage.read(key: 'api_key') ?? '';
      final raw = p.getString('works') ?? '[]';
      final list = (jsonDecode(raw) as List).map((e) => Map<String,dynamic>.from(e as Map)).toList();
      if (!mounted) return;
      final saved = p.getString('pending_task');
      final job = saved == null ? null : Map<String,dynamic>.from(jsonDecode(saved) as Map);
      setState(() { prefs = p; works = list; address.text = p.getString('server') ?? ''; token.text = key; pending = job; ready = true; });
      if (job != null) await resumePending();
    } catch (e) { if (mounted) { setState(() => ready = true); notify('读取设置失败：$e'); } }
  }
  void notify(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
  Future<void> persist() async {
    if (!await (prefs ?? await SharedPreferences.getInstance()).setString('works', jsonEncode(works))) { throw Exception('无法保存作品记录'); }
  }
  AceApi api() => AceApi(address.text, key: token.text.trim());
  Future<void> check() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (checking) return;
    setState(() { checking = true; connection = '连接中…'; });
    AceApi? a;
    try {
      a = api(); await a.health();
      await (prefs ?? await SharedPreferences.getInstance()).setString('server', address.text.trim());
      await storage.write(key: 'api_key', value: token.text.trim());
      if (mounted) setState(() => connection = '连接成功，设置已保存');
    } catch (e) { if (mounted) setState(() => connection = '连接失败：$e'); }
    finally { a?.close(); if (mounted) setState(() => checking = false); }
  }
  Future<void> generateLyrics() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (busy || !ready || pending != null || instrumental) return;
    setState(() => autoLyrics = true);
    if (prompt.text.trim().isEmpty) { notify('请先输入音乐描述，再点击 AI 创作'); return; }
    if (address.text.trim().isEmpty) { setState(() => tab = 2); notify('请先设置服务器'); return; }
    if (lyrics.text.trim().isNotEmpty) {
      final replace = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('重新创作歌词？'),content:const Text('新歌词将替换现有歌词，生成失败则保留原文。'),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),
          TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('重新创作'))]));
      if (replace != true || !mounted || busy || pending != null) return;
    }
    setState(() { busy = true; writingLyrics = true; status = '正在创作歌词…'; });
    AceApi? a;
    try {
      a = api();
      final text = await a.createLyrics(prompt:prompt.text.trim(), style:style=='自定义'?custom.text.trim():style,
        duration:duration,voice:voice);
      if (!mounted) return;
      setState(() { lyrics.text=text; status='歌词已生成，可直接修改后生成音乐'; });
    } catch(e) {
      if (mounted) setState(()=>status='歌词创作失败：$e');
    } finally { a?.close(); if(mounted) setState(() { busy=false; writingLyrics=false; }); }
  }
  Future<void> generate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (busy || !ready) return;
    if (pending != null) { await resumePending(); return; }
    if (prompt.text.trim().isEmpty) { notify('请输入音乐描述'); return; }
    if (!instrumental && lyrics.text.trim().isEmpty) { notify('请输入歌词，或先点击 AI 创作'); return; }
    if (address.text.trim().isEmpty) { setState(() => tab = 2); notify('请先设置服务器'); return; }
    if (style == '自定义' && custom.text.trim().isEmpty) { notify('请输入自定义风格'); return; }
    AceApi? a;
    setState(() { busy = true; status = '正在提交创作任务…'; });
    try {
      a = api();
      final description = prompt.text.trim();
      final payload = AceApi.payload(prompt: description, lyrics: lyrics.text,
        instrumental: instrumental, duration: duration,
        voice: {'自动':'自动','男声':'male vocals','女声':'female vocals','男女合唱':'male and female duet'}[voice]!,
        style: style == '自定义' ? custom.text : style);
      final p = prefs ?? await SharedPreferences.getInstance();
      await p.setString('server', address.text.trim());
      await storage.write(key: 'api_key', value: token.text.trim());
      final id = await a.submit(payload);
      final job = <String,dynamic>{'id':id,'server':address.text.trim(),
        'description':description,'name':songName.text.trim().isEmpty ? description.characters.take(20).toString() : songName.text.trim(),'payload':payload};
      if (!await p.setString('pending_task',jsonEncode(job))) {
        throw Exception('无法保存任务编号：$id');
      }
      pending = job;
      if (!mounted) return;
      await collect(a,job);
    } catch(e) {
      if (mounted) setState(() => status = pending == null ? '提交失败：$e' : '任务已保留，可继续获取：$e');
    } finally { a?.close(); if(mounted) setState(() => busy = false); }
  }
  Future<void> resumePending() async {
    final job = pending;
    if (!mounted || busy || job == null) return;
    setState(() { busy = true; status = '正在恢复创作任务…'; });
    AceApi? a;
    try {
      a = AceApi(job['server'] as String,key:token.text.trim());
      await collect(a,job);
    } catch(e) {
      if (mounted) setState(() => status = pending == null ? '生成失败：$e' : '任务已保留，可继续获取：$e');
    } finally { a?.close(); if(mounted) setState(() => busy = false); }
  }
  Future<void> clearPending() async {
    final p = prefs ?? await SharedPreferences.getInstance();
    if (!await p.remove('pending_task')) throw Exception('无法清除本地任务记录');
    pending = null;
  }
  Future<void> collect(AceApi a, Map<String,dynamic> job) async {
    final id = job['id'] as String;
    final description = job['description'] as String;
    final payload = Map<String,dynamic>.from(job['payload'] as Map);
    setState(() => status = '正在排队或生成音乐…');
    List<Map<String,dynamic>>? result;
    final deadline = DateTime.now().add(const Duration(minutes: 45));
    int failures = 0;
    while (mounted && DateTime.now().isBefore(deadline)) {
      try {
        result = await a.query(id);
        failures = 0;
        if (result != null) break;
        if (mounted && status != '正在排队或生成音乐…') setState(() => status = '正在排队或生成音乐…');
      } on AceTaskFailed catch(e) {
        await clearPending();
        if (mounted) setState(() => status = '生成失败：$e');
        return;
      } catch(e) {
        failures++;
        if (failures >= 3) rethrow;
        if (mounted) setState(() => status = '连接暂时中断，正在重试…');
      }
      await Future<void>.delayed(Duration(seconds:failures == 0 ? 3 : 8));
    }
    if (!mounted) return;
    if (result == null) throw Exception('等待时间较长，请继续获取原任务');
    setState(() => status = '正在保存作品…');
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/muse_works');
    await folder.create(recursive:true);
    final safeId = id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'),'_');
    int saved = 0;
    for (final entry in result.asMap().entries) {
      final item = entry.value;
      final url = item['file'];
      if (url is! String || url.isEmpty) continue;
      final stem = 'task_${safeId}_${entry.key}';
      final existing = works.where((w)=>w['file']=='$stem.wav' || w['file']=='$stem.mp3').firstOrNull;
      if (existing != null) {
        final previous = File('${folder.path}/${existing['file']}');
        if (await previous.exists() && await previous.length()>0) { saved++; continue; }
      }
      final bytes = await a.download(url);
      final ext = AceApi.audioExtension(bytes);
      final name = '$stem.$ext';
      final file = File('${folder.path}/$name');
      final tmp = File('${file.path}.part');
      await tmp.writeAsBytes(bytes,flush:true);
      await tmp.rename(file.path);
      if (!mounted) return;
      final metas = item['metas'];
      works.removeWhere((w)=>w['file']=='$stem.wav' || w['file']=='$stem.mp3');
      works.insert(0,{'name':job['name'] ?? description.characters.take(20).toString(),'file':name,
        'lyrics':item['lyrics'] ?? payload['lyrics'],'style':payload['prompt'],
        'duration':metas is Map ? (metas['duration'] ?? payload['audio_duration']) : payload['audio_duration']});
      await persist();
      saved++;
    }
    if (saved == 0) throw const FormatException('服务器没有返回可保存的音频');
    await persist();
    await clearPending();
    if (mounted) setState(() { status = '创作任务完成'; tab = 1; });
  }
  Future<void> forgetPending() async {
    if (busy || pending == null) return;
    final yes = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
      title:const Text('放弃获取此任务？'),
      content:const Text('只删除手机上的任务记录，不会停止电脑上的音乐生成。'),
      actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),
        TextButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('放弃'))]));
    if (yes != true || !mounted || busy) return;
    try { await clearPending(); if(mounted) setState(()=>status='已放弃获取原任务'); }
    catch(e) { notify('操作失败：$e'); }
  }
  Future<File> localFile(Map<String,dynamic> w) async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/muse_works/${w['file']}');
  }
  Future<void> play(Map<String,dynamic> w) async {
    try {
      if (playing == w['file'] && player.playing) { await player.pause(); return; }
      if (playing != w['file']) {
        await player.setFilePath((await localFile(w)).path);
        if (mounted) setState(() => playing = w['file'] as String);
      } else if (player.processingState == ProcessingState.completed) {
        await player.seek(Duration.zero);
      }
      await player.play();
    } catch(e) { notify('播放失败：$e'); }
  }
  Future<void> action(String action, Map<String,dynamic> w, BuildContext anchor) async {
    try {
      final box = anchor.findRenderObject() as RenderBox?;
      final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
      if (action == 'share') {
        final f = await localFile(w);
        final ext = f.path.toLowerCase().endsWith('.wav') ? 'wav' : 'mp3';
        await Share.shareXFiles([XFile(f.path, mimeType: ext == 'wav' ? 'audio/wav' : 'audio/mpeg', name: '${w['name']}.$ext')],
          subject: w['name'].toString(), sharePositionOrigin: origin);
      } else if (action == 'lyrics') {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/muse_lyrics.txt');
        await f.writeAsString(w['lyrics']?.toString() ?? '');
        await Share.shareXFiles([XFile(f.path)], sharePositionOrigin: origin);
      } else if (action == 'rename') {
        if (!mounted) return;
        final c = TextEditingController(text: w['name'].toString());
        final name = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('重命名'), content: TextField(controller: c, autofocus: true),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx,c.text.trim()),child: const Text('保存'))]));
        if (name != null && name.isNotEmpty && mounted) { setState(() => w['name']=name); await persist(); }
      } else if (action == 'delete') {
        if (!mounted) return;
        final yes = await showDialog<bool>(context: context,builder: (ctx)=>AlertDialog(
          title: const Text('删除这首作品？'), actions: [
            TextButton(onPressed: ()=>Navigator.pop(ctx,false),child: const Text('取消')),
            TextButton(onPressed: ()=>Navigator.pop(ctx,true),child: const Text('删除'))]));
        if (yes != true || !mounted) return;
        if (playing == w['file']) { await player.stop(); playing = null; }
        final f = await localFile(w); if(await f.exists()) await f.delete();
        if (mounted) setState(()=>works.remove(w)); await persist();
      }
    } catch(e) { notify('操作失败：$e'); }
  }
  Widget panel(Widget child) => Card(margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    child: Padding(padding: const EdgeInsets.all(12),child: child));
  Widget title(String s) => Text(s,style: const TextStyle(fontSize: 15,fontWeight: FontWeight.w600,color: Color(0xff40236f)));
  Widget choice(String label, bool active, VoidCallback? tap, {bool large = false}) =>
    Semantics(button: true, selected: active, child: Material(
      color: active ? purple : const Color(0xffede5f7),
      borderRadius: BorderRadius.circular(large ? 14 : 24),
      child: InkWell(
        borderRadius: BorderRadius.circular(large ? 14 : 24),
        onTap: tap == null ? null : () { FocusManager.instance.primaryFocus?.unfocus(); tap(); },
        child: Padding(padding: EdgeInsets.symmetric(horizontal: large ? 12 : 14, vertical: large ? 12 : 8),
          child: Center(child: Text(label, style: TextStyle(fontSize: 14, fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? Colors.white : const Color(0xff8063a8))))),
      ),
    ));
  Widget toggle(String first, String second, bool firstActive, ValueChanged<bool>? changed) =>
    Row(children: [
      Expanded(child: choice(first, firstActive, changed == null ? null : () => changed(true), large: true)),
      const SizedBox(width: 8),
      Expanded(child: choice(second, !firstActive, changed == null ? null : () => changed(false), large: true)),
    ]);
  Widget field(TextEditingController controller, String hint, {int lines = 3, int? limit}) =>
    TextField(controller: controller, minLines: lines, maxLines: lines, maxLength: limit,
      onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      textInputAction: lines > 1 ? TextInputAction.newline : TextInputAction.done,
      onSubmitted: (_) => FocusManager.instance.primaryFocus?.unfocus(),
      enabled: !busy, style: const TextStyle(fontSize: 14, height: 1.45, color: Color(0xff302044)),
      decoration: InputDecoration(hintText: hint, hintStyle: const TextStyle(color: Color(0xffa89ab9),fontSize: 14),
        contentPadding: const EdgeInsets.all(14), counterStyle: const TextStyle(color: Color(0xff9686aa),fontSize: 11)));
  Widget createPage() => Column(children: [
    Expanded(child: ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding: const EdgeInsets.fromLTRB(20,8,20,8),children: [
      const Text('让灵感成为音乐', style: TextStyle(fontSize: 25,fontWeight: FontWeight.w700,color: Color(0xff302044))),
      const SizedBox(height: 3),
      const Text('属于你的 AI 音乐工作室',style: TextStyle(fontSize: 13,color: Color(0xff8063a8))),
      const SizedBox(height: 14),
      toggle('创作歌曲','纯音乐',!instrumental,busy ? null : (v)=>setState(()=>instrumental=!v)),
      const SizedBox(height:12),
      title('歌曲名称'), const SizedBox(height:6),
      field(songName,'输入歌曲名称（选填）',lines:1,limit:60),
      const SizedBox(height:10),
      title('音乐描述'), const SizedBox(height:6),
      field(prompt,'描述你想创作的音乐，风格、情绪、场景、乐器…',lines:3,limit:500),
      if(!instrumental) ...[
        const SizedBox(height: 6), title('歌词'), const SizedBox(height:6),
        toggle(writingLyrics?'创作中…':'AI 创作','自定义歌词',autoLyrics,busy || pending != null ? null : (v){
          if(v) { generateLyrics(); } else { setState(()=>autoLyrics=false); }
        }),
        const SizedBox(height:8),
        field(lyrics,autoLyrics?'点击 AI 创作生成歌词，也可以直接编辑':'输入你的歌词',lines:5),
        const SizedBox(height:12),
      ],
      title('音乐风格'), const SizedBox(height:6),
      LayoutBuilder(builder:(context, constraints) => Wrap(spacing:8,runSpacing:8,
        children:['流行','民谣','古风','摇滚','电子','爵士','古典','自定义'].map((v)=>SizedBox(
          width:(constraints.maxWidth-24)/4,
          child:choice(v,style==v,busy?null:()=>setState(()=>style=v)))).toList())),
      if(style=='自定义') ...[const SizedBox(height:8),field(custom,'输入音乐风格',lines:1)],
      const SizedBox(height:12),
      Row(children:[
        Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          const Text('歌曲时长',style:TextStyle(fontSize:12,color:Color(0xff9686aa))),
          DropdownButtonHideUnderline(child:DropdownButton<int>(isExpanded:true,isDense:true,value:duration,
            items:[30,60,120,180,300].map((v)=>DropdownMenuItem(value:v,child:Text(v==30?'30 秒':'${v~/60} 分钟',style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600)))).toList(),
            onChanged:busy?null:(v)=>setState(()=>duration=v!)))
        ]))),
        if(!instrumental) ...[const SizedBox(width:10),Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          const Text('演唱人声',style:TextStyle(fontSize:12,color:Color(0xff9686aa))),
          DropdownButtonHideUnderline(child:DropdownButton<String>(isExpanded:true,isDense:true,value:voice,
            items:['自动','男声','女声','男女合唱'].map((v)=>DropdownMenuItem(value:v,child:Text(v,style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600)))).toList(),
            onChanged:busy?null:(v)=>setState(()=>voice=v!)))
        ])))],
      ]),
    ])),
    Padding(padding:const EdgeInsets.fromLTRB(20,6,20,10),child:Column(mainAxisSize:MainAxisSize.min,children:[
      DecoratedBox(decoration:BoxDecoration(borderRadius:BorderRadius.circular(16),
        gradient:LinearGradient(colors:busy?[const Color(0xffb49bdb),const Color(0xff9b83bd)]:[const Color(0xff9b6de3),const Color(0xff6331b4)])),
        child:Material(color:Colors.transparent,borderRadius:BorderRadius.circular(16),
          child:InkWell(borderRadius:BorderRadius.circular(16),onTap:busy||!ready?null:generate,
            child:SizedBox(height:50,child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
              const Icon(Icons.auto_awesome,color:Colors.white,size:19),const SizedBox(width:8),
              Text(writingLyrics?'正在创作歌词…':busy?'正在创作…':pending!=null?'继续获取作品':'生成音乐',style:const TextStyle(color:Colors.white,fontSize:16,fontWeight:FontWeight.w600))
            ]))))),
      if(busy) const Padding(padding:EdgeInsets.only(top:8),child:LinearProgressIndicator()),
      if(!busy && pending!=null) TextButton(onPressed:forgetPending,child:const Text('放弃获取原任务')),
      if(status.isNotEmpty) Padding(padding:const EdgeInsets.only(top:6),child:InkWell(onTap:()=>showDialog<void>(context:context,builder:(ctx)=>AlertDialog(title:const Text('任务信息'),content:SingleChildScrollView(child:SelectableText(status)),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('关闭'))])),child:Text(status,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:12)))),
    ])),
  ]);
  Widget worksPage() => ListView(padding:const EdgeInsets.all(20),children:[
    const Text('我的作品',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:Color(0xff302044))),
    const SizedBox(height:16),
    if(works.isEmpty) panel(const Text('还没有作品，去创作第一首音乐吧。')),
    for(final w in works) Padding(padding:const EdgeInsets.only(bottom:10),child:panel(Row(children:[
      Container(width:48,height:48,decoration:BoxDecoration(color:const Color(0xffede5f7),borderRadius:BorderRadius.circular(12)),child:const Icon(Icons.music_note,color:purple)),
      const SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(w['name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontWeight:FontWeight.w600)),Text('AI 生成 · ${w['duration']} 秒')])),
      StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>IconButton(onPressed:()=>play(w),icon:Icon(playing==w['file'] && s.data?.playing==true && s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle,color:purple,size:32))),
      Builder(builder:(anchor)=>PopupMenuButton<String>(onSelected:(a)=>action(a,w,anchor),itemBuilder:(c)=>const [
        PopupMenuItem(value:'share',child:Text('分享 / 导出音频')),PopupMenuItem(value:'lyrics',child:Text('导出歌词')),PopupMenuItem(value:'rename',child:Text('重命名')),PopupMenuItem(value:'delete',child:Text('删除作品'))])),
    ]))),
    if(playing!=null) StreamBuilder<Duration>(stream:player.positionStream,builder:(c,s){
      final total=player.duration?.inMilliseconds??0;
      final pos=(s.data?.inMilliseconds??0).clamp(0,total).toDouble();
      return panel(Slider(value:pos,max:total>0?total.toDouble():1,onChanged:total>0?(v)=>player.seek(Duration(milliseconds:v.toInt())):null));
    }),
  ]);
  Widget settingsPage() => ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
    const Text('我的',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:Color(0xff302044))),
    const SizedBox(height:16),panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      title('服务器设置'),const SizedBox(height:12),
      TextField(controller:address,onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,onSubmitted:(_)=>FocusManager.instance.primaryFocus?.unfocus(),enabled:!busy&&!checking&&pending==null,keyboardType:TextInputType.url,autocorrect:false,decoration:const InputDecoration(labelText:'服务器地址',hintText:'http://192.168.1.100:8001')),
      const SizedBox(height:12),TextField(controller:token,onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,onSubmitted:(_)=>FocusManager.instance.primaryFocus?.unfocus(),enabled:!busy&&!checking&&pending==null,obscureText:true,decoration:const InputDecoration(labelText:'API Key（可选）')),
      const SizedBox(height:12),FilledButton(onPressed:busy||checking||pending!=null?null:check,child:Text(checking?'连接中…':'测试连接并保存')),
      if(connection.isNotEmpty) Text(connection),
      const SizedBox(height:8),const Text('手机和电脑接入同一局域网。公网服务器必须使用 HTTPS。'),
    ])),const SizedBox(height:16),panel(const Text('MUSE 0.1 · ACE-Step 1.5\n开发测试版 · 暂不收费')),
  ]);
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(backgroundColor:pale,surfaceTintColor:Colors.transparent,toolbarHeight:54,title:Row(children:[Container(width:34,height:34,decoration:BoxDecoration(color:purple,borderRadius:BorderRadius.circular(10)),child:const Icon(Icons.graphic_eq,color:Colors.white,size:22)),const SizedBox(width:9),const Text('MUSE',style:TextStyle(fontSize:23,fontWeight:FontWeight.w700,color:Color(0xff40236f)))]),
      actions:[if(MediaQuery.viewInsetsOf(context).bottom>0) IconButton(tooltip:'收起键盘',onPressed:()=>FocusManager.instance.primaryFocus?.unfocus(),icon:const Icon(Icons.keyboard_hide_outlined,color:purple)),IconButton(onPressed:(){ FocusManager.instance.primaryFocus?.unfocus(); setState(()=>tab=2); },icon:const Icon(Icons.settings_outlined,color:purple))]),
    body:SafeArea(child:GestureDetector(behavior:HitTestBehavior.translucent,onTap:()=>FocusManager.instance.primaryFocus?.unfocus(),child:IndexedStack(index:tab,children:[createPage(),worksPage(),settingsPage()]))),
    bottomNavigationBar:SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(16,3,16,5),
      child:Material(color:Colors.white,borderRadius:BorderRadius.circular(23),elevation:0,
        child:Row(children:[
          for(final entry in [(Icons.auto_awesome_outlined,'创作'),(Icons.library_music_outlined,'作品'),(Icons.person_outline,'我的')].asMap().entries)
            Expanded(child:Semantics(button:true,selected:tab==entry.key,child:InkWell(
              borderRadius:BorderRadius.circular(20),onTap:(){ FocusManager.instance.primaryFocus?.unfocus(); setState(()=>tab=entry.key); },
              child:Padding(padding:const EdgeInsets.symmetric(vertical:9),child:Column(mainAxisSize:MainAxisSize.min,children:[
                Icon(entry.value.$1,size:24,color:tab==entry.key?purple:const Color(0xffaa9cbd)),
                const SizedBox(height:3),Text(entry.value.$2,style:TextStyle(fontSize:11,fontWeight:tab==entry.key?FontWeight.w600:FontWeight.w400,color:tab==entry.key?purple:const Color(0xffaa9cbd)))
              ])))))
        ]))))); 
  @override void dispose(){ player.dispose(); songName.dispose(); prompt.dispose();lyrics.dispose();custom.dispose();address.dispose();token.dispose();super.dispose(); }
}
