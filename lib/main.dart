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
  final prompt = TextEditingController(), lyrics = TextEditingController(),
    custom = TextEditingController(), address = TextEditingController(),
    token = TextEditingController();
  final storage = const FlutterSecureStorage();
  final player = AudioPlayer();
  SharedPreferences? prefs;
  List<Map<String,dynamic>> works = [];
  int tab = 0, duration = 30;
  String style = '流行', voice = '自动', status = '', connection = '';
  String? playing;
  bool instrumental = false, autoLyrics = true, busy = false, checking = false;
  @override void initState() { super.initState(); load(); }
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final key = await storage.read(key: 'api_key') ?? '';
      final raw = p.getString('works') ?? '[]';
      final list = (jsonDecode(raw) as List).map((e) => Map<String,dynamic>.from(e as Map)).toList();
      if (!mounted) return;
      setState(() { prefs = p; works = list; address.text = p.getString('server') ?? ''; token.text = key; });
    } catch (e) { if (mounted) notify('读取设置失败：$e'); }
  }
  void notify(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
  Future<void> persist() async {
    await (prefs ?? await SharedPreferences.getInstance()).setString('works', jsonEncode(works));
  }
  AceApi api() => AceApi(address.text, key: token.text.trim());
  Future<void> check() async {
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
  Future<void> generate() async {
    if (busy) return;
    if (prompt.text.trim().isEmpty) { notify('请输入音乐描述'); return; }
    if (!instrumental && !autoLyrics && lyrics.text.trim().isEmpty) { notify('请输入歌词'); return; }
    if (address.text.trim().isEmpty) { setState(() => tab = 2); notify('请先设置服务器'); return; }
    if (style == '自定义' && custom.text.trim().isEmpty) { notify('请输入自定义风格'); return; }
    AceApi? a;
    setState(() { busy = true; status = '正在提交创作任务…'; });
    try {
      a = api();
      final description = prompt.text.trim();
      final payload = AceApi.payload(prompt: description, lyrics: lyrics.text,
        instrumental: instrumental, autoLyrics: autoLyrics, duration: duration,
        voice: {'自动':'自动','男声':'male vocals','女声':'female vocals','男女合唱':'male and female duet'}[voice]!,
        style: style == '自定义' ? custom.text : style);
      final id = await a.submit(payload);
      if (!mounted) return;
      setState(() => status = '正在排队或生成音乐…');
      List<Map<String,dynamic>>? result;
      final deadline = DateTime.now().add(const Duration(minutes: 45));
      while (mounted && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 3));
        if (!mounted) return;
        result = await a.query(id);
        if (result != null) break;
      }
      if (!mounted) return;
      if (result == null) throw Exception('等待超时，服务器任务可能仍在执行');
      setState(() => status = '正在保存作品…');
      final dir = await getApplicationDocumentsDirectory();
      final folder = Directory('${dir.path}/muse_works');
      await folder.create(recursive: true);
      for (final item in result) {
        final url = item['file'];
        if (url is! String || url.isEmpty) continue;
        final bytes = await a.download(url);
        final name = '${DateTime.now().microsecondsSinceEpoch}.mp3';
        final file = File('${folder.path}/$name');
        await file.writeAsBytes(bytes, flush: true);
        final metas = item['metas'];
        works.insert(0, {'name': description.characters.take(20).toString(), 'file': name,
          'lyrics': item['lyrics'] ?? payload['lyrics'], 'style': payload['prompt'],
          'duration': metas is Map ? (metas['duration'] ?? payload['audio_duration']) : payload['audio_duration']});
        await persist();
      }
      if (!mounted) return;
      setState(() { status = '创作任务完成'; tab = 1; });
    } catch(e) { if (mounted) setState(() => status = '生成未完成：$e'); }
    finally { a?.close(); if(mounted) setState(() => busy = false); }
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
        await Share.shareXFiles([XFile(f.path, mimeType: 'audio/mpeg', name: '${w['name']}.mp3')],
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
    child: Padding(padding: const EdgeInsets.all(16),child: child));
  Widget title(String s) => Text(s,style: const TextStyle(fontSize: 16,fontWeight: FontWeight.w600,color: Color(0xff40236f)));
  Widget createPage() => ListView(padding: const EdgeInsets.fromLTRB(20,8,20,24),children: [
    const Text('让灵感成为音乐', style: TextStyle(fontSize: 27,fontWeight: FontWeight.bold,color: Color(0xff302044))),
    const Text('属于你的 AI 音乐工作室',style: TextStyle(color: Color(0xff8063a8))),
    const SizedBox(height: 20),
    SegmentedButton<bool>(segments: const [ButtonSegment(value:false,label:Text('创作歌曲')),ButtonSegment(value:true,label:Text('纯音乐'))],
      selected:{instrumental},onSelectionChanged: busy ? null : (s)=>setState(()=>instrumental=s.first)),
    const SizedBox(height:16), title('音乐描述'), const SizedBox(height:8),
    TextField(controller:prompt,maxLines:4,maxLength:500,decoration:const InputDecoration(hintText:'描述你想创作的音乐，风格、情绪、场景、乐器…')),
    if(!instrumental) ...[
      title('歌词'), const SizedBox(height:8),
      SegmentedButton<bool>(segments:const [ButtonSegment(value:true,label:Text('AI 创作')),ButtonSegment(value:false,label:Text('自定义歌词'))],
        selected:{autoLyrics},onSelectionChanged:busy ? null : (s)=>setState(()=>autoLyrics=s.first)),
      const SizedBox(height:8),
      if(autoLyrics) panel(const Text('根据音乐描述自动创作歌词')) else TextField(controller:lyrics,maxLines:5,decoration:const InputDecoration(hintText:'输入你的歌词')),
      const SizedBox(height:16),
    ],
    title('音乐风格'), const SizedBox(height:8),
    Wrap(spacing:8,runSpacing:8,children:['流行','民谣','古风','摇滚','电子','爵士','古典','自定义'].map((s)=>ChoiceChip(
      label:Text(s),selected:style==s,onSelected:busy ? null : (_)=>setState(()=>style=s))).toList()),
    if(style=='自定义') TextField(controller:custom,decoration:const InputDecoration(hintText:'音乐风格')),
    const SizedBox(height:16),
    Row(children:[
      Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[title('歌曲时长'),
        DropdownButton<int>(isExpanded:true,value:duration,items:[30,60,120,180,300].map((v)=>DropdownMenuItem(value:v,child:Text(v==30?'30 秒':'${v~/60} 分钟'))).toList(),onChanged:busy?null:(v)=>setState(()=>duration=v!))]))),
      if(!instrumental) ...[const SizedBox(width:12),Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[title('演唱人声'),
        DropdownButton<String>(isExpanded:true,value:voice,items:['自动','男声','女声','男女合唱'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:busy?null:(v)=>setState(()=>voice=v!))])))],
    ]),
    const SizedBox(height:20),
    FilledButton.icon(style:FilledButton.styleFrom(backgroundColor:purple,minimumSize:const Size.fromHeight(54)),onPressed:busy?null:generate,
      icon:const Icon(Icons.auto_awesome),label:Text(busy?'正在创作…':'生成音乐')),
    if(busy) const Padding(padding:EdgeInsets.only(top:12),child:LinearProgressIndicator()),
    if(status.isNotEmpty) Padding(padding:const EdgeInsets.only(top:12),child:Text(status,textAlign:TextAlign.center)),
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
  Widget settingsPage() => ListView(padding:const EdgeInsets.all(20),children:[
    const Text('我的',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:Color(0xff302044))),
    const SizedBox(height:16),panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      title('服务器设置'),const SizedBox(height:12),
      TextField(controller:address,enabled:!busy&&!checking,keyboardType:TextInputType.url,autocorrect:false,decoration:const InputDecoration(labelText:'服务器地址',hintText:'http://192.168.1.100:8001')),
      const SizedBox(height:12),TextField(controller:token,enabled:!busy&&!checking,obscureText:true,decoration:const InputDecoration(labelText:'API Key（可选）')),
      const SizedBox(height:12),FilledButton(onPressed:busy||checking?null:check,child:Text(checking?'连接中…':'测试连接并保存')),
      if(connection.isNotEmpty) Text(connection),
      const SizedBox(height:8),const Text('手机和电脑接入同一局域网。公网服务器必须使用 HTTPS。'),
    ])),const SizedBox(height:16),panel(const Text('MUSE 0.1 · ACE-Step 1.5\n开发测试版 · 暂不收费')),
  ]);
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(backgroundColor:pale,title:const Row(children:[Icon(Icons.graphic_eq,color:purple),SizedBox(width:8),Text('MUSE',style:TextStyle(fontWeight:FontWeight.bold,color:Color(0xff40236f)))]),
      actions:[IconButton(onPressed:()=>setState(()=>tab=2),icon:const Icon(Icons.settings_outlined,color:purple))]),
    body:SafeArea(child:IndexedStack(index:tab,children:[createPage(),worksPage(),settingsPage()])),
    bottomNavigationBar:NavigationBar(backgroundColor:Colors.white,indicatorColor:const Color(0xffede5f7),selectedIndex:tab,onDestinationSelected:(v)=>setState(()=>tab=v),destinations:const [
      NavigationDestination(icon:Icon(Icons.auto_awesome),label:'创作'),NavigationDestination(icon:Icon(Icons.library_music_outlined),label:'作品'),NavigationDestination(icon:Icon(Icons.person_outline),label:'我的')]));
  @override void dispose(){ player.dispose(); prompt.dispose();lyrics.dispose();custom.dispose();address.dispose();token.dispose();super.dispose(); }
}
