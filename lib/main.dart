import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ace_api.dart';
import 'engine_settings.dart';

const purple = Color(0xff7546cb);
const pale = Color(0xfff7f4fc);
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(androidNotificationChannelId:'com.museai.muse.playback',
    androidNotificationChannelName:'MUSE 音乐播放',androidNotificationOngoing:true);
  runApp(const MuseApp());
}
class MuseApp extends StatelessWidget {
  const MuseApp({super.key});
  @override Widget build(BuildContext context)=>MaterialApp(
    title:'MUSE',debugShowCheckedModeBanner:false,themeMode:ThemeMode.light,
    theme:ThemeData(useMaterial3:true,colorScheme:ColorScheme.fromSeed(seedColor:purple),
      scaffoldBackgroundColor:pale,inputDecorationTheme:InputDecorationTheme(filled:true,fillColor:Colors.white,
        border:OutlineInputBorder(borderRadius:BorderRadius.circular(16),borderSide:BorderSide.none)),
      cardTheme:const CardThemeData(color:Colors.white,elevation:0)),home:const Studio());
}
class Studio extends StatefulWidget {
  const Studio({super.key});
  @override State<Studio> createState() => _StudioState();
}
class _StudioState extends State<Studio> {
  final songName = TextEditingController();
  final search = TextEditingController();
  Timer? draftTimer;
  StreamSubscription<int?>? indexSub;
  StreamSubscription<Duration>? durationSaveSub;
  final currentTrack=ValueNotifier<Map<String,dynamic>?>(null);
  List<Map<String,dynamic>> playbackQueue=[];
  bool loadingPlayback=false;
  String playMode='顺序播放';
  int lastSavedSecond=-1;
  String? previousLyrics;
  final prompt = TextEditingController(), lyrics = TextEditingController(),
    custom = TextEditingController(), address = TextEditingController(),
    token = TextEditingController();
  final storage = const FlutterSecureStorage();
  final player = AudioPlayer();
  SharedPreferences? prefs;
  Color get ink=>const Color(0xff302044);
  Color get heading=>const Color(0xff40236f);
  Color get muted=>const Color(0xff8063a8);
  Color get subtle=>const Color(0xff9686aa);
  Color get tint=>const Color(0xffede5f7);
  Color get accent=>purple;
  Color get pageBg=>pale;
  Color get panelBg=>Colors.white;
  Map<String,dynamic>? pending;
  List<Map<String,dynamic>> musicJobs=[];
  final monitoring=<Map<String,dynamic>>{};
  final cancellingMusic=<Map<String,dynamic>>{};
  bool submittingMusic=false, taskCenterOpen=false;
  Future<void> jobWrites=Future<void>.value();
  bool isTerminal(Map<String,dynamic> j)=>['succeeded','failed','cancelled','discarded'].contains(j['phase']);
  int get activeMusic=>musicJobs.where((j)=>!isTerminal(j)).length;
  bool ready = false, cancelling = false, taskViewOpen=false;
  final adminKey = TextEditingController();
  List<Map<String,dynamic>> works = [];
  int tab = 0, duration = 30;
  String style = '自动', voice = '自动', status = '', connection = '';
  String? playing;
  bool instrumental = false, busy = false, checking = false, writingLyrics = false;
  @override void initState() {
    super.initState();
    for(final c in [songName,prompt,lyrics,custom]) { c.addListener(scheduleDraft); }
    search.addListener(() { if(mounted) setState((){}); });
    indexSub=player.currentIndexStream.listen((i){
      if(!mounted || i==null || i<0 || i>=playbackQueue.length || loadingPlayback)return;
      updateTrack(playbackQueue[i]);
    });
    durationSaveSub=player.positionStream.listen((pos){
      if(loadingPlayback || !player.playing || pos.inSeconds%5!=0 || pos.inSeconds==lastSavedSecond)return;
      lastSavedSecond=pos.inSeconds;
      unawaited(rememberPlayback());
    });
    load();
  }
  void updateTrack(Map<String,dynamic> w){
    if(!mounted)return;
    lastSavedSecond=-1;
    setState(()=>playing=w['file'] as String);
    currentTrack.value=w;
  }
  Future<void> rememberPlayback() async{
    final p=prefs;final id=playing;
    if(p==null || id==null)return;
    final position=player.position.inMilliseconds;
    await p.setString('last_playing',id);
    await p.setInt('last_position',position);
  }
  Future<void> setPlayMode(String mode) async{
    await player.setShuffleModeEnabled(mode=='随机播放');
    await player.setLoopMode(mode=='单曲循环'?LoopMode.one:mode=='列表循环'?LoopMode.all:LoopMode.off);
    if(mounted)setState(()=>playMode=mode);
    await prefs?.setString('play_mode',mode);
  }
  static const styles=['自动','流行','民谣','古风','摇滚','电子','爵士','古典','轻音乐','中国风','说唱','自定义'];
  List<String> get selectedStyles=>style.split('、');
  String get resolvedStyle=>selectedStyles.where((v)=>v!='自动').map((v)=>v=='自定义'?custom.text.trim():v).where((v)=>v.isNotEmpty).join(', ');
  void toggleStyle(String v){
    final selected=selectedStyles.where((x)=>x!='自动').toList();
    if(v=='自动'){style='自动';}
    else{if(selected.contains(v)){selected.remove(v);}else{selected.add(v);}style=selected.isEmpty?'自动':selected.join('、');}
    scheduleDraft();
  }
  void scheduleDraft() {
    if(!ready) return;
    draftTimer?.cancel();
    draftTimer=Timer(const Duration(milliseconds:150),saveDraft);
  }
  Future<void> saveDraft() async {
    final p=prefs;
    if(p!=null) await p.setString('draft',jsonEncode(draft()));
  }
  Map<String,dynamic> draft()=>{'name':songName.text,'prompt':prompt.text,'lyrics':lyrics.text,
    'custom':custom.text,'style':style,'duration':duration,'voice':voice,'instrumental':instrumental};
  void applyDraft(Map<String,dynamic> d) {
    songName.text=d['name']?.toString()??'';
    prompt.text=d['prompt']?.toString()??'';
    lyrics.text=d['lyrics']?.toString()??'';
    custom.text=d['custom']?.toString()??'';
    final st=d['style'];
    final selected=(st is String?st.split('、'):<String>[]).where(styles.contains).toSet().toList();
    style=selected.isEmpty?'自动':selected.join('、');
    final dur=d['duration'];
    duration=[15,30,60,120,180,300].contains(dur)?dur as int:30;
    final v=d['voice'];
    voice=['自动','男声','女声','男女合唱'].contains(v)?v as String:'自动';
    instrumental=d['instrumental']==true;
    previousLyrics=null;
  }
  Future<void> newDraft() async {
    if(busy || pending!=null) return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('开始新的创作？'),content:const Text('将清空当前草稿，不影响已保存的作品。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('取消')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('新建'))]));
    if(yes==true && mounted && !busy) { setState(()=>applyDraft({})); await saveDraft(); }
  }
  Future<void> editLyrics() async {
    if(busy) return;
    final c=TextEditingController(text:lyrics.text);
    final value=await Navigator.push<String>(context,MaterialPageRoute(builder:(ctx)=>Scaffold(
      appBar:AppBar(title:const Text('编辑歌词'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,c.text),child:const Text('完成'))]),
      body:SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:Column(children:[
        Expanded(child:TextField(controller:c,maxLines:null,expands:true,textAlignVertical:TextAlignVertical.top,decoration:const InputDecoration(hintText:'输入歌词'))),
        TextButton(onPressed:c.clear,child:const Text('清空歌词'))
      ]))))));
    if(mounted && value!=null) { lyrics.text=value; await saveDraft(); }
    await Future<void>.delayed(const Duration(milliseconds:350));
    c.dispose();
  }
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final key = await storage.read(key: 'api_key') ?? '';
      final admin = await storage.read(key:'admin_key') ?? '';
      final raw = p.getString('works') ?? '[]';
      final list = (jsonDecode(raw) as List).map((e) => Map<String,dynamic>.from(e as Map)).toList();
      if (!mounted) return;
      final saved = p.getString('pending_task');
      final job = saved == null ? null : Map<String,dynamic>.from(jsonDecode(saved) as Map);
      final records=(jsonDecode(p.getString('music_jobs')??'[]') as List).map((v)=>Map<String,dynamic>.from(v as Map)).toList();
      if(job!=null && job['kind']!='lyrics' && !records.any((v)=>v['id']==job['id']))records.insert(0,job);
      setState(() {
        prefs=p; works=list; address.text=p.getString('server')??''; token.text=key; adminKey.text=admin; pending=job?['kind']=='lyrics'?job:null; musicJobs=records;
        try { final d=p.getString('draft'); if(d!=null) applyDraft(Map<String,dynamic>.from(jsonDecode(d) as Map)); } catch(_) {}
        ready=true;
      });
      try{
        final mode=p.getString('play_mode')??'顺序播放';
        if(['顺序播放','列表循环','随机播放','单曲循环'].contains(mode))await setPlayMode(mode);
        final old=works.where((w)=>w['file']==p.getString('last_playing')).firstOrNull;
        if(old!=null && mounted)await loadQueue(old,position:Duration(milliseconds:p.getInt('last_position')??0));
      }catch(_){}
      if(job!=null && job['kind']!='lyrics'){await saveMusicJobs();await p.remove('pending_task');}
      if(mounted){
        for(final j in musicJobs.where((j)=>!isTerminal(j)).toList()){unawaited(monitorMusic(j));}
        if(pending!=null)unawaited(resumePending());
      }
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
  String newRequestId()=>List.generate(24,(_)=>math.Random.secure().nextInt(256).toRadixString(16).padLeft(2,'0')).join();
  Future<void> saveMusicJobs(){
    final snapshot=jsonEncode(musicJobs);
    final next=jobWrites.catchError((Object _){}).then((_)async{
      final p=prefs??await SharedPreferences.getInstance();
      if(!await p.setString('music_jobs',snapshot))throw Exception('无法保存音乐任务记录');
    });
    jobWrites=next;return next;
  }
  void updateJob(Map<String,dynamic> j,String message,{String? phase}){
    if(isTerminal(j)&&phase!=j['phase'])return;
    if(phase!=null)j['phase']=phase;
    j['message']=message;
    if(j['kind']=='lyrics')status=message;
    if(mounted)setState((){});
  }
  Future<void> finishJob(Map<String,dynamic> j,String phase,String message)async{
    if(isTerminal(j)&&j['phase']!=phase)return;
    updateJob(j,message,phase:phase);
    if(j['kind']=='lyrics'){await clearPending();}
    else{await saveMusicJobs();}
  }
  Future<void> savePending(Map<String,dynamic> job) async{
    if(job['kind']!='lyrics'){
      if(!musicJobs.contains(job))musicJobs.insert(0,job);
      await saveMusicJobs();return;
    }
    final p=prefs??await SharedPreferences.getInstance();
    if(!await p.setString('pending_task',jsonEncode(job)))throw Exception('无法保存任务');
    pending=job;
  }
  Future<void> submitIntent(AceApi a,Map<String,dynamic> job) async{
    if(job['submitted']!=false)return;
    if(!await a.supportsGateway())throw const FormatException('请更新电脑端 MUSE 服务后再提交');
    final body=Map<String,dynamic>.from(job['payload'] as Map)..['client_request_id']=job['id'];
    final id=job['kind']=='lyrics'?await a.submitLyrics(body):await a.submit(body);
    if(id!=job['id'])throw const FormatException('服务端任务编号不一致，请检查网关版本');
    job['submitted']=true;
    await savePending(job);
    if(mounted)setState((){});
  }
  Future<void> generateLyrics() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (busy || !ready || pending != null || instrumental) return;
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
      final payload=<String,dynamic>{'prompt':prompt.text.trim(),'style':resolvedStyle,
        'duration':duration,'voice':voice};
      final p=prefs??await SharedPreferences.getInstance();
      await p.setString('server',address.text.trim());
      await storage.write(key:'api_key',value:token.text.trim());
      final job=<String,dynamic>{'id':newRequestId(),'submitted':false,'server':address.text.trim(),'kind':'lyrics','created':DateTime.now().toIso8601String(),'payload':payload,'description':prompt.text.trim(),'draft':draft()};
      await savePending(job);await submitIntent(a,job);
      if(mounted){setState((){});unawaited(showTask());await collect(a,job);}
    } catch(e) {
      if (mounted) setState(()=>status='歌词创作失败：$e');
    } finally { a?.close(); if(mounted) setState(() { busy=false; writingLyrics=false; }); }
  }
  Future<void> generate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (busy || submittingMusic || !ready) return;
    if(pending!=null){await resumePending();return;}
    if (activeMusic>=5) {notify('最多保留5个进行中的音乐任务，请先完成或取消已有任务');return;}
    if (prompt.text.trim().isEmpty) { notify('请输入音乐描述'); return; }
    if (!instrumental && lyrics.text.trim().isEmpty) { notify('请输入歌词，或先点击 AI 生成歌词'); return; }
    if (address.text.trim().isEmpty) { setState(() => tab = 2); notify('请先设置服务器'); return; }
    if (selectedStyles.contains('自定义') && custom.text.trim().isEmpty) { notify('请输入自定义风格'); return; }
    setState(()=>submittingMusic=true);
    try {
      final description=prompt.text.trim();
      final payload=AceApi.payload(prompt:description,lyrics:lyrics.text,instrumental:instrumental,duration:duration,
        voice:{'自动':'自动','男声':'male vocals','女声':'female vocals','男女合唱':'male and female duet'}[voice]!,style:resolvedStyle);
      final job=<String,dynamic>{'id':newRequestId(),'submitted':false,'server':address.text.trim(),'kind':'music',
        'created':DateTime.now().toIso8601String(),'description':description,'name':songName.text.trim().isEmpty?description.characters.take(20).toString():songName.text.trim(),
        'payload':payload,'draft':draft(),'phase':'submitting','message':'正在提交任务…'};
      final p=prefs??await SharedPreferences.getInstance();
      await p.setString('server',address.text.trim());await storage.write(key:'api_key',value:token.text.trim());
      await savePending(job);
      if(!mounted)return;
      setState((){});
      unawaited(monitorMusic(job));
      unawaited(showTask(job));
    }catch(e){notify('无法保存创作任务：$e');}
    finally{if(mounted)setState(()=>submittingMusic=false);}
  }
  Future<void> monitorMusic(Map<String,dynamic> job)async{
    if(!mounted||isTerminal(job)||!monitoring.add(job))return;
    AceApi? a;
    try{
      a=AceApi(job['server'] as String,key:token.text.trim());
      updateJob(job,'正在连接服务器…');
      await submitIntent(a,job);
      await collect(a,job);
    }catch(e){
      if(!isTerminal(job))updateJob(job,'任务已保留，点击继续获取：$e',phase:'retry');
      try{await saveMusicJobs();}catch(_){}
    }finally{a?.close();monitoring.remove(job);if(mounted)setState((){});}
  }
  Future<void> resumePending() async {
    final job = pending;
    if (!mounted || busy || job == null) return;
    setState(() { busy = true; writingLyrics=job['kind']=='lyrics'; status = '正在恢复创作任务…'; });
    AceApi? a;
    try {
      a = AceApi(job['server'] as String,key:token.text.trim());
      await submitIntent(a,job);
      await collect(a,job);
    } catch(e) {
      if (mounted) setState(() => status = pending == null ? '生成失败：$e' : '任务已保留，可继续获取：$e');
    } finally { a?.close(); if(mounted) setState(() {busy = false;writingLyrics=false;}); }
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
    final isLyrics=job['kind']=='lyrics';
    updateJob(job,isLyrics?'正在排队或生成歌词…':'正在排队或生成音乐…',phase:'running');
    List<Map<String,dynamic>>? result;
    final deadline = DateTime.now().add(const Duration(minutes: 45));
    int failures = 0;
    while (mounted && !isTerminal(job) && DateTime.now().isBefore(deadline)) {
      try {
        result = await a.query(id);
        if(!mounted||isTerminal(job))return;
        failures = 0;
        if (result != null) break;
        if(mounted)updateJob(job,a.taskState=='cancelling'?'正在停止服务器任务…':a.taskState=='queued'?'排队中 · 前方 ${a.ahead} 个任务':isLyrics?'正在生成歌词…':'正在生成音乐…',phase:a.taskState=='queued'?'queued':a.taskState=='cancelling'?'cancelling':'running');
      } on AceTaskCancelled {
        await finishJob(job,'cancelled','任务已取消');
        return;
      } on AceTaskFailed catch(e) {
        await finishJob(job,'failed','生成失败：$e');
        return;
      } catch(e) {
        failures++;
        if (failures >= 3) rethrow;
        if (mounted) updateJob(job,'连接暂时中断，正在重试…');
      }
      await Future<void>.delayed(Duration(seconds:failures == 0 ? 3 : 8));
    }
    if (!mounted||isTerminal(job)) return;
    if (result == null) throw Exception('等待时间较长，请继续获取原任务');
    if(isLyrics){
      final value=result.firstOrNull?['lyrics'];
      if(value is! String || value.trim().isEmpty) throw const FormatException('歌词为空');
      previousLyrics=lyrics.text;lyrics.text=value;await saveDraft();await clearPending();
      if(mounted)setState(()=>status='歌词已生成，可修改后生成音乐');return;
    }
    updateJob(job,'正在保存作品…',phase:'saving');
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
        'lyrics':payload['lyrics'],'style':payload['prompt'],'draft':job['draft'],'created':DateTime.now().toIso8601String(),
        'duration':metas is Map ? (metas['duration'] ?? payload['audio_duration']) : payload['audio_duration']});
      await persist();
      saved++;
    }
    if (saved == 0) throw const FormatException('服务器没有返回可保存的音频');
    await persist();
    await finishJob(job,'succeeded','创作任务完成');
    if(mounted)notify('《${job['name']??description}》创作完成');
  }
  Future<void> showTask([Map<String,dynamic>? selected]) async {
    final job=selected??pending??musicJobs.where((j)=>!isTerminal(j)).firstOrNull;
    if(taskViewOpen || !mounted || job==null)return;
    final titleText=job['kind']=='lyrics'?'AI 歌词创作':(job['name']??job['description']).toString();
    final started=DateTime.tryParse(job['created']?.toString()??'')??DateTime.now();
    taskViewOpen=true;
    try {
      await showModalBottomSheet<void>(context:context,isScrollControlled:true,backgroundColor:pageBg,showDragHandle:true,builder:(ctx)=>SafeArea(
        child:StreamBuilder<int>(stream:Stream.periodic(const Duration(milliseconds:500),(v)=>v),builder:(c,s){
          final lyricJob=job['kind']=='lyrics';
          final active=lyricJob?pending==job:!isTerminal(job);
          final message=lyricJob?status:job['message']?.toString()??'等待连接';
          final completed=lyricJob?!active&&status.startsWith('歌词已生成'):job['phase']=='succeeded';
          final elapsed=DateTime.now().difference(started);
          return Padding(padding:const EdgeInsets.fromLTRB(26,10,26,28),child:Column(mainAxisSize:MainAxisSize.min,children:[
            Text(active?'正在创作':completed?'创作完成':'任务结束',style:TextStyle(fontSize:24,fontWeight:FontWeight.bold,color:heading)),
            const SizedBox(height:28),
            Container(width:152,height:152,decoration:BoxDecoration(shape:BoxShape.circle,color:tint,boxShadow:[BoxShadow(color:accent.withValues(alpha:.17),blurRadius:34,spreadRadius:10)]),
              alignment:Alignment.center,child:active?MuseWave():Icon(completed?Icons.check_circle:Icons.info_outline,color:accent,size:72)),
            const SizedBox(height:28),
            Text(titleText,textAlign:TextAlign.center,style:TextStyle(fontSize:20,fontWeight:FontWeight.w700,color:heading)),
            const SizedBox(height:10),Text(message,textAlign:TextAlign.center,maxLines:4,overflow:TextOverflow.ellipsis),
            if(active) ...[SizedBox(height:8),Text('已用时 ${clock(elapsed)}',style:TextStyle(color:accent))],
            const SizedBox(height:22),
            if(active) ...[
              SizedBox(width:double.infinity,child:FilledButton(onPressed:()=>Navigator.pop(ctx),child:const Text('后台创作'))),
              SizedBox(width:double.infinity,child:OutlinedButton(onPressed:(lyricJob?cancelling:cancellingMusic.contains(job))?null:()=>lyricJob?cancelPending():cancelMusic(job),child:Text((lyricJob?cancelling:cancellingMusic.contains(job))?'正在取消…':'取消创作'))),
              Text('返回其他页面不会停止服务器任务。',style:TextStyle(fontSize:12,color:subtle))
            ] else ...[
              if(completed&&job['kind']!='lyrics')SizedBox(width:double.infinity,child:FilledButton(onPressed:(){Navigator.pop(ctx);if(mounted)setState(()=>tab=1);},child:const Text('查看作品'))),
              SizedBox(width:double.infinity,child:OutlinedButton(onPressed:()=>Navigator.pop(ctx),child:const Text('继续创作')))
            ]
          ]));
        })
      ));
    }finally{taskViewOpen=false;}
  }
  Future<void> cancelMusic(Map<String,dynamic> job)async{
    if(isTerminal(job)||cancellingMusic.contains(job))return;
    if(job['submitted']==false){notify('提交尚未确认，请先继续获取任务');return;}
    if(job['phase']=='saving'){notify('音乐已完成，正在保存作品');return;}
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('取消创作？'),content:Text('停止《${job['name']}》的服务器任务，不影响其他歌曲。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('返回')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('取消创作'))]));
    if(yes!=true||!mounted||isTerminal(job)||job['phase']=='saving'||!cancellingMusic.add(job))return;
    setState((){});AceApi? a;
    try{
      a=AceApi(job['server'] as String,key:token.text.trim());
      final state=await a.cancel(job['id'] as String);
      if(!isTerminal(job)){
        if(state=='cancelled')await finishJob(job,'cancelled','服务器已确认取消');
        else if(state=='cancelling')updateJob(job,'正在停止服务器任务…',phase:'cancelling');
        if(!isTerminal(job)&&!monitoring.contains(job))unawaited(monitorMusic(job));
      }
    }catch(e){notify('无法确认取消：$e');}
    finally{a?.close();cancellingMusic.remove(job);if(mounted)setState((){});}
  }
  Future<void> discardMusicRecord(Map<String,dynamic> j)async{
    if(monitoring.contains(j)||isTerminal(j))return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('清除本地任务记录？'),content:const Text('只清除手机记录，不代表服务器任务已取消。请在确认任务失效或无需获取时使用。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('返回')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('清除'))]));
    if(yes==true&&mounted&&!monitoring.contains(j)&&!isTerminal(j)){
      await finishJob(j,'discarded','已清除本地记录，服务器状态未知');
    }
  }
  Future<void> showTaskCenter() async{
    if(taskCenterOpen||!mounted)return;taskCenterOpen=true;
    try{
      await showModalBottomSheet<void>(context:context,isScrollControlled:true,showDragHandle:true,builder:(ctx)=>SafeArea(child:SizedBox(
        height:MediaQuery.sizeOf(ctx).height*.68,child:StreamBuilder<int>(stream:Stream.periodic(const Duration(milliseconds:500),(v)=>v),builder:(c,s){
          return ListView(padding:const EdgeInsets.fromLTRB(18,4,18,24),children:[
            Text('创作任务 · $activeMusic 个进行中',style:const TextStyle(fontSize:23,fontWeight:FontWeight.bold)),
            const SizedBox(height:12),
            if(pending!=null)ListTile(leading:Icon(Icons.auto_awesome,color:accent),title:Text('AI 歌词创作'),subtitle:Text(status),onTap:(){Navigator.pop(ctx);unawaited(showTask());},trailing:!busy?TextButton(onPressed:resumePending,child:const Text('继续获取')):null),
            if(musicJobs.isEmpty&&pending==null)const Text('还没有创作任务'),
            for(final j in musicJobs)Card(child:Padding(padding:const EdgeInsets.all(10),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              ListTile(contentPadding:EdgeInsets.zero,leading:Icon(isTerminal(j)?j['phase']=='succeeded'?Icons.check_circle:Icons.info_outline:Icons.music_note,color:accent),title:Text((j['name']??j['description']).toString()),subtitle:Text(j['message']?.toString()??'等待连接'),onTap:(){Navigator.pop(ctx);unawaited(showTask(j));}),
              Wrap(spacing:8,children:[
                if(!isTerminal(j)&&!monitoring.contains(j))TextButton(onPressed:()=>monitorMusic(j),child:const Text('继续获取')),
                if(!isTerminal(j)&&j['submitted']!=false)TextButton(onPressed:cancellingMusic.contains(j)?null:()=>cancelMusic(j),child:const Text('取消')),
                if(!isTerminal(j)&&!monitoring.contains(j))TextButton(onPressed:()=>discardMusicRecord(j),child:const Text('清除失效记录')),
                if(j['phase']=='failed'||j['phase']=='cancelled')TextButton(onPressed:busy?null:(){final d=j['draft'];if(d is Map){setState((){applyDraft(Map<String,dynamic>.from(d));tab=0;});Navigator.pop(ctx);unawaited(saveDraft());}},child:const Text('恢复草稿')),
                if(isTerminal(j))TextButton(onPressed:()async{musicJobs.remove(j);await saveMusicJobs();if(mounted)setState((){});},child:const Text('清除记录')),
                if(j['phase']=='succeeded')TextButton(onPressed:(){Navigator.pop(ctx);setState(()=>tab=1);},child:const Text('查看作品'))
              ])
            ])))
          ]);
        })
      )));
    }finally{taskCenterOpen=false;}
  }
  Future<void> cancelPending() async {
    final job=pending;
    if(job==null || cancelling)return;
    if(job['submitted']==false){notify('提交结果尚未确认，请先继续获取任务');return;}
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('取消创作？'),content:const Text('将请求服务器停止此任务。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('继续创作')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('取消创作'))]));
    if(yes!=true || !mounted || pending!=job)return;
    setState(()=>cancelling=true);
    AceApi? a;
    try {
      a=AceApi(job['server'] as String,key:token.text.trim());
      final state=await a.cancel(job['id'] as String);
      if(!mounted)return;
      setState(()=>status=state=='cancelled'?'服务器已确认取消':state=='cancelling'?'正在停止服务器任务…':'任务已经结束，请获取结果');
      if(!busy && pending==job) await resumePending();
    }catch(e){notify('无法确认取消：$e');}
    finally{a?.close();if(mounted)setState(()=>cancelling=false);}
  }
  Future<void> discardMissing() async {
    final job=pending;if(job==null||busy)return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('清除本地任务记录？'),content:const Text('仅清除本地记录，不保证服务器任务停止。只有确认服务器不存在此任务时使用。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('返回')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('清除'))]));
    if(yes==true&&mounted&&pending==job&&!busy){await clearPending();setState(()=>status='已清除本地任务记录');}
  }
  bool openingEngine=false;
  Future<void> modelSettings() async {
    if(checking||openingEngine)return;
    if(address.text.trim().isEmpty){notify('请先设置服务器地址');return;}
    if(adminKey.text.trim().isEmpty){
      final key=await showDialog<String>(context:context,builder:(ctx){
        var value='';
        return AlertDialog(title:const Text('管理员验证'),content:Column(mainAxisSize:MainAxisSize.min,children:[
          const Text('密钥位于电脑端 muse_data/admin_key.txt。'),
          const SizedBox(height:12),
          TextField(obscureText:true,autocorrect:false,enableSuggestions:false,onChanged:(v)=>value=v,decoration:const InputDecoration(hintText:'管理员密钥'))
        ]),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,value.trim()),child:const Text('继续'))]);
      });
      if(!mounted||key==null||key.isEmpty)return;
      adminKey.text=key;
    }
    if(!mounted)return;
    setState(()=>openingEngine=true);
    AceApi? api;
    try{
      final client=AceApi(address.text,key:adminKey.text.trim());
      api=client;
      final data=await client.readConfig();
      await storage.write(key:'admin_key',value:adminKey.text.trim());
      if(!mounted)return;
      await Navigator.push<void>(context,MaterialPageRoute(builder:(_)=>EngineSettingsPage(api:client,initial:data)));
    }catch(e){notify('无法打开引擎管理：$e');}
    finally{api?.close();if(mounted)setState(()=>openingEngine=false);}
  }
  Future<File> localFile(Map<String,dynamic> w) async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/muse_works/${w['file']}');
  }
  Future<void> loadQueue(Map<String,dynamic> w,{Duration position=Duration.zero}) async{
    if(loadingPlayback)return;
    loadingPlayback=true;
    try{
      final available=<Map<String,dynamic>>[];
      final sources=<AudioSource>[];
      for(final item in List<Map<String,dynamic>>.of(works)){
        final file=await localFile(item);
        if(!await file.exists())continue;
        available.add(item);
        sources.add(AudioSource.uri(Uri.file(file.path),tag:MediaItem(id:item['file'].toString(),title:item['name'].toString(),artist:'MUSE')));
      }
      final index=available.indexWhere((item)=>item['file']==w['file']);
      if(index<0)throw const FileSystemException('本地音频文件不存在');
      await player.pause();
      playbackQueue=available;
      await player.setAudioSource(ConcatenatingAudioSource(children:sources),initialIndex:index,initialPosition:position);
      final actual=player.duration;
      if(actual!=null&&actual>Duration.zero){w['duration']=actual.inMilliseconds/1000;await persist();}
      updateTrack(w);
    }finally{loadingPlayback=false;}
  }
  Future<void> play(Map<String,dynamic> w) async {
    if(loadingPlayback)return;
    try {
      if (playing == w['file'] && player.playing && player.processingState!=ProcessingState.completed) {
        await player.pause();await rememberPlayback();return;
      }
      if (playing != w['file']) {
        await rememberPlayback();
        await loadQueue(w);
      } else if(player.processingState==ProcessingState.completed){
        await player.seek(Duration.zero);
      }
      await player.play();
    } catch(e) { notify('播放失败：$e'); }
  }
  Future<void> skip(bool next) async{
    if(loadingPlayback)return;
    try{
      if(next && player.hasNext)await player.seekToNext();
      if(!next && player.hasPrevious)await player.seekToPrevious();
      await rememberPlayback();
    }catch(e){notify('切换歌曲失败：$e');}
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
      } else if (action == 'detail') {
        await showPlayer(w);
      } else if (action == 'recreate') {
        if(busy || pending!=null) { notify('请先结束当前任务'); return; }
        final d=w['draft']; if(d is! Map) { notify('此旧作品没有保存完整创作参数'); return; }
        setState(() { applyDraft(Map<String,dynamic>.from(d)); songName.text=w['name'].toString(); tab=0; }); await saveDraft();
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
        if(playbackQueue.any((item)=>item['file']==w['file'])){
          await player.stop();playbackQueue=[];playing=null;currentTrack.value=null;
          await prefs?.remove('last_playing');await prefs?.remove('last_position');
        }
        final f = await localFile(w); if(await f.exists()) await f.delete();
        if (mounted) setState(()=>works.remove(w)); await persist();
      }
    } catch(e) { notify('操作失败：$e'); }
  }
  String clock(Duration d)=>'${d.inMinutes.toString().padLeft(2,'0')}:${(d.inSeconds%60).toString().padLeft(2,'0')}';
  Future<void> showPlayer(Map<String,dynamic> w) async {
    if(playing!=w['file']) { unawaited(play(w)); }
    await Navigator.push<void>(context,MaterialPageRoute(builder:(ctx)=>Scaffold(
      appBar:AppBar(title:const Text('正在播放')),
      body:ValueListenableBuilder<Map<String,dynamic>?>(valueListenable:currentTrack,builder:(context,track,_){
        final item=track??w;
        final plain=(item['lyrics']??'').toString().replaceAll(RegExp(r'^\[[^\]]+\]\s*',multiLine:true),'').trim();
        return SafeArea(child:Padding(padding:const EdgeInsets.all(22),child:Column(children:[
          Text(item['name'].toString(),textAlign:TextAlign.center,style:TextStyle(fontSize:28,fontWeight:FontWeight.bold,color:heading)),
          const SizedBox(height:14),
          Expanded(child:plain.isEmpty?Center(child:Column(mainAxisSize:MainAxisSize.min,children:[Container(width:176,height:176,decoration:BoxDecoration(shape:BoxShape.circle,color:tint),child:Center(child:Icon(Icons.graphic_eq,size:76,color:accent))),const SizedBox(height:18),Text('纯音乐',style:TextStyle(color:muted))])):SingleChildScrollView(key:ValueKey(item['file']),child:Padding(padding:const EdgeInsets.symmetric(vertical:16,horizontal:4),child:Text(plain,textAlign:TextAlign.center,style:TextStyle(fontSize:19,height:1.9,color:muted))))),
          StreamBuilder<Duration>(stream:player.positionStream,builder:(c,s){
            final total=player.duration??Duration.zero;
            final pos=s.data??Duration.zero;
            return Column(children:[Slider(value:pos.inMilliseconds.clamp(0,total.inMilliseconds).toDouble(),max:math.max(1,total.inMilliseconds).toDouble(),onChanged:total>Duration.zero?(v)=>player.seek(Duration(milliseconds:v.toInt())):null),
              Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[Text(clock(pos)),Text(clock(total))])]);
          }),
          StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>Row(mainAxisAlignment:MainAxisAlignment.center,children:[
            IconButton(iconSize:32,onPressed:player.hasPrevious?()=>skip(false):null,icon:const Icon(Icons.skip_previous)),
            IconButton(iconSize:60,color:accent,onPressed:()=>play(item),icon:Icon(s.data?.playing==true && s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle)),
            IconButton(iconSize:32,onPressed:player.hasNext?()=>skip(true):null,icon:const Icon(Icons.skip_next))
          ])),
          StatefulBuilder(builder:(c,update)=>DropdownButton<String>(value:playMode,items:['顺序播放','列表循环','随机播放','单曲循环'].map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),onChanged:(v)async{if(v!=null){await setPlayMode(v);if(c.mounted)update((){});}}))
        ])));
      })
    )));
  }
  Widget panel(Widget child) => Card(margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    child: Padding(padding: const EdgeInsets.all(12),child: child));
  Widget title(String s) => Text(s,style: TextStyle(fontSize: 15,fontWeight: FontWeight.w600,color: heading));
  Widget choice(String label, bool active, VoidCallback? tap, {bool large = false}) =>
    Semantics(button: true, selected: active, child: Material(
      color: active ? purple : tint,
      borderRadius: BorderRadius.circular(large ? 14 : 24),
      child: InkWell(
        borderRadius: BorderRadius.circular(large ? 14 : 24),
        onTap: tap == null ? null : () { FocusManager.instance.primaryFocus?.unfocus(); tap(); },
        child: Padding(padding: EdgeInsets.symmetric(horizontal: large ? 12 : 14, vertical: large ? 12 : 8),
          child: Center(child: Text(label, style: TextStyle(fontSize: 14, fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? Colors.white : muted)))),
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
      enabled: !busy, style: TextStyle(fontSize: 14, height: 1.45, color: ink),
      decoration: InputDecoration(hintText: hint, hintStyle: TextStyle(color: subtle,fontSize: 14),
        contentPadding: EdgeInsets.all(14), counterStyle: TextStyle(color: subtle,fontSize: 11)));
  bool get keyboardOpen=>MediaQuery.viewInsetsOf(context).bottom>0;
  Widget createPage() => Column(children: [
    Expanded(child: ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding: const EdgeInsets.fromLTRB(20,8,20,8),children: [
      Row(children:[Expanded(child:Text('让灵感成为音乐', style: TextStyle(fontSize: 25,fontWeight: FontWeight.w700,color: ink))),TextButton(onPressed:busy||pending!=null?null:newDraft,child:Text('新建'))]),
      const SizedBox(height: 3),
      Text('属于你的 AI 音乐工作室',style: TextStyle(fontSize: 13,color: muted)),
      const SizedBox(height: 14),
      toggle('创作歌曲','纯音乐',!instrumental,busy ? null : (v)=>setState((){instrumental=!v;scheduleDraft();})),
      const SizedBox(height:12),
      title('歌曲名称'), const SizedBox(height:6),
      field(songName,'输入歌曲名称（选填）',lines:1,limit:60),
      const SizedBox(height:10),
      title('音乐描述'), const SizedBox(height:6),
      field(prompt,'描述你想创作的音乐，风格、情绪、场景、乐器…',lines:3,limit:500),
      Wrap(spacing:6,children:['午后咖啡馆','江南烟雨','治愈钢琴曲','热血摇滚'].map((v)=>ActionChip(label:Text(v),onPressed:busy?null:(){if(prompt.text.isEmpty){prompt.text=v;}else{prompt.text='${prompt.text}，$v';}})).toList()),
      if(!instrumental) ...[
        const SizedBox(height: 6), title('歌词'), const SizedBox(height:6),
        field(lyrics,'输入歌词，或点击下方按钮让 AI 创作',lines:5),
        ValueListenableBuilder<TextEditingValue>(valueListenable:lyrics,builder:(c,v,_)=>Wrap(alignment:WrapAlignment.end,spacing:2,children:[
          if(previousLyrics!=null) TextButton(onPressed:busy?null:(){setState((){final old=lyrics.text;lyrics.text=previousLyrics!;previousLyrics=old;});},child:const Text('撤销替换')),
          TextButton(onPressed:busy?null:editLyrics,child:const Text('全屏编辑')),
          if(v.text.isNotEmpty)TextButton(onPressed:busy?null:(){setState((){previousLyrics=lyrics.text;lyrics.clear();});},child:const Text('清空歌词'))
        ])),
        ValueListenableBuilder<TextEditingValue>(valueListenable:lyrics,builder:(c,v,_)=>SizedBox(width:double.infinity,child:FilledButton.icon(
          onPressed:busy||pending!=null?null:generateLyrics,icon:Icon(v.text.trim().isEmpty?Icons.auto_awesome:Icons.refresh),
          label:Text(writingLyrics?'正在生成歌词…':v.text.trim().isEmpty?'AI 生成歌词':'重新生成歌词')))),
        const SizedBox(height:12),
      ],
      Row(children:[title('音乐风格'),const Spacer(),Text('可多选',style:TextStyle(fontSize:12,color:subtle))]), const SizedBox(height:6),
      LayoutBuilder(builder:(context, constraints) => Wrap(spacing:8,runSpacing:8,
        children:styles.map((v)=>SizedBox(
          width:(constraints.maxWidth-(constraints.maxWidth<310?16:24))/(constraints.maxWidth<310?3:4),
          child:choice(v,selectedStyles.contains(v),busy?null:()=>setState(()=>toggleStyle(v))))).toList())),
      if(selectedStyles.contains('自定义')) ...[const SizedBox(height:8),field(custom,'输入音乐风格',lines:1)],
      const SizedBox(height:12),
      Row(children:[
        Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('歌曲时长',style:TextStyle(fontSize:12,color:subtle)),
          DropdownButtonHideUnderline(child:DropdownButton<int>(isExpanded:true,isDense:true,value:duration,
            items:[15,30,60,120,180,300].map((v)=>DropdownMenuItem(value:v,child:Text(v<60?'$v 秒':'${v~/60} 分钟',style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600)))).toList(),
            onChanged:busy?null:(v)=>setState((){duration=v!;scheduleDraft();})))
        ]))),
        if(!instrumental) ...[const SizedBox(width:10),Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('演唱人声',style:TextStyle(fontSize:12,color:subtle)),
          DropdownButtonHideUnderline(child:DropdownButton<String>(isExpanded:true,isDense:true,value:voice,
            items:['自动','男声','女声','男女合唱'].map((v)=>DropdownMenuItem(value:v,child:Text(v,style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600)))).toList(),
            onChanged:busy?null:(v)=>setState((){voice=v!;scheduleDraft();})))
        ])))],
      ]),
    ])),
    if(!keyboardOpen)Padding(padding:const EdgeInsets.fromLTRB(20,6,20,10),child:Column(mainAxisSize:MainAxisSize.min,children:[
      DecoratedBox(decoration:BoxDecoration(borderRadius:BorderRadius.circular(16),
        gradient:LinearGradient(colors:busy?[const Color(0xffb49bdb),const Color(0xff9b83bd)]:[const Color(0xff9b6de3),const Color(0xff6331b4)])),
        child:Material(color:Colors.transparent,borderRadius:BorderRadius.circular(16),
          child:InkWell(borderRadius:BorderRadius.circular(16),onTap:busy||submittingMusic||!ready?null:generate,
            child:SizedBox(height:50,child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
              const Icon(Icons.auto_awesome,color:Colors.white,size:19),const SizedBox(width:8),
              Text(writingLyrics?'正在创作歌词…':submittingMusic?'正在提交…':busy?'正在创作…':'生成${duration<60?"$duration秒":"${duration~/60}分钟"}${instrumental?"纯音乐":"歌曲"}',style:const TextStyle(color:Colors.white,fontSize:16,fontWeight:FontWeight.w600))
            ]))))),
      if(pending!=null||activeMusic>0) Padding(padding:const EdgeInsets.only(top:8),child:Material(color:Colors.white,borderRadius:BorderRadius.circular(14),child:InkWell(
        borderRadius:BorderRadius.circular(14),onTap:showTaskCenter,child:Padding(padding:const EdgeInsets.symmetric(horizontal:12,vertical:8),child:Row(children:[
          const MuseWave(),const SizedBox(width:10),Expanded(child:Text(pending!=null?(status.isEmpty?'歌词任务进行中':status):'$activeMusic 个音乐任务进行中',maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:13,color:muted))),
          const Icon(Icons.chevron_right,color:purple,size:20)
        ]))))),
      if(pending!=null&&!busy) Wrap(alignment:WrapAlignment.center,children:[
        TextButton(onPressed:resumePending,child:const Text('继续获取歌词')),
        TextButton(onPressed:discardMissing,child:const Text('清除失效记录'))
      ]),
      if(pending==null&&status.isNotEmpty) Padding(padding:const EdgeInsets.only(top:6),child:InkWell(onTap:()=>showDialog<void>(context:context,builder:(ctx)=>AlertDialog(title:const Text('任务信息'),content:SingleChildScrollView(child:SelectableText(status)),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('关闭'))])),child:Text(status,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(fontSize:12)))),
    ])),
  ]);
  String workDuration(Map<String,dynamic> w){final n=w['duration'];return n is num&&n.isFinite&&n>=0?clock(Duration(seconds:n.round())):'—';}
  bool isInstrumentalWork(Map<String,dynamic> w){final t=(w['lyrics']??'').toString().trim().toLowerCase();return t.isEmpty||t=='[instrumental]'||t=='[inst]';}
  Widget worksPage() => ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
    Row(children:[Expanded(child:Text('我的作品',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:ink))),Text('${works.length} 首',style:TextStyle(color:muted,fontSize:13))]),
    const SizedBox(height:16),
    TextField(controller:search,textInputAction:TextInputAction.search,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),decoration:InputDecoration(prefixIcon:const Icon(Icons.search),hintText:'搜索歌曲名称',suffixIcon:search.text.isEmpty?null:IconButton(tooltip:'清除搜索',onPressed:search.clear,icon:const Icon(Icons.close)))),
    const SizedBox(height:12),
    if(works.isEmpty) panel(Padding(padding:const EdgeInsets.symmetric(vertical:24),child:Column(children:[Icon(Icons.library_music_outlined,size:44,color:muted),const SizedBox(height:12),const Text('还没有作品'),const SizedBox(height:8),TextButton(onPressed:()=>setState(()=>tab=0),child:const Text('创作第一首音乐'))]))),
    if(works.isNotEmpty&&!works.any((w)=>w['name'].toString().toLowerCase().contains(search.text.trim().toLowerCase())))panel(const Padding(padding:EdgeInsets.all(12),child:Text('没有找到匹配的作品'))),
    for(final w in works.where((w)=>w['name'].toString().toLowerCase().contains(search.text.trim().toLowerCase()))) Padding(padding:const EdgeInsets.only(bottom:10),child:panel(Row(children:[
      Container(width:48,height:48,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(12)),child:Icon(Icons.music_note,color:accent)),
      const SizedBox(width:12),Expanded(child:InkWell(onTap:()=>showPlayer(w),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(w['name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(fontWeight:FontWeight.w600)),Text('${isInstrumentalWork(w)?'纯音乐':'歌曲'} · ${workDuration(w)}',style:TextStyle(fontSize:12,color:muted))]))),
      StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>IconButton(onPressed:()=>play(w),icon:Icon(playing==w['file'] && s.data?.playing==true && s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle,color:accent,size:32))),
      Builder(builder:(anchor)=>PopupMenuButton<String>(onSelected:(a)=>action(a,w,anchor),itemBuilder:(c)=>const [
        PopupMenuItem(value:'detail',child:Text('播放与歌词')),PopupMenuItem(value:'recreate',child:Text('再次创作')),PopupMenuItem(value:'share',child:Text('分享 / 导出音频')),PopupMenuItem(value:'lyrics',child:Text('导出歌词')),PopupMenuItem(value:'rename',child:Text('重命名')),PopupMenuItem(value:'delete',child:Text('删除作品'))])),
    ]))),
  ]);
  Widget settingsPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
    Text('我的',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:ink)),
    const SizedBox(height:22),
    Text('服务器连接',style:TextStyle(fontSize:13,fontWeight:FontWeight.w600,color:muted)),
    const SizedBox(height:8),
    panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      TextField(controller:address,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!busy&&!checking&&pending==null&&activeMusic==0&&!submittingMusic,keyboardType:TextInputType.url,autocorrect:false,
        decoration:const InputDecoration(labelText:'服务器地址',hintText:'http://192.168.1.100:8001',prefixIcon:Icon(Icons.dns_outlined))),
      const Divider(height:18),
      TextField(controller:token,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!busy&&!checking&&pending==null&&activeMusic==0&&!submittingMusic,obscureText:true,autocorrect:false,enableSuggestions:false,
        decoration:const InputDecoration(labelText:'API Key（可选）',prefixIcon:Icon(Icons.key_outlined))),
      const SizedBox(height:12),
      SizedBox(width:double.infinity,child:FilledButton(onPressed:busy||checking||pending!=null||activeMusic>0||submittingMusic?null:check,child:Text(checking?'连接中…':'测试连接并保存'))),
      if(connection.isNotEmpty)Padding(padding:const EdgeInsets.only(top:8),child:Text(connection,style:TextStyle(color:muted,fontSize:13))),
    ])),
    const SizedBox(height:20),
    Text('开发管理',style:TextStyle(fontSize:13,fontWeight:FontWeight.w600,color:muted)),
    const SizedBox(height:8),
    panel(Column(children:[
      ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.tune_rounded,color:purple),
        title:const Text('引擎管理',style:TextStyle(fontWeight:FontWeight.w600)),
        subtitle:const Text('音乐、歌词模型及运行参数'),
        trailing:openingEngine?const SizedBox(width:20,height:20,child:CircularProgressIndicator(strokeWidth:2)):const Icon(Icons.chevron_right),
        onTap:openingEngine?null:modelSettings),
      const Divider(height:1),
      ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.key_outlined,color:purple),title:const Text('管理员密钥'),
        subtitle:Text(adminKey.text.trim().isEmpty?'未设置':'已设置 · 点击修改'),trailing:const Icon(Icons.chevron_right),onTap:()async{
          var value=adminKey.text;
          final result=await showDialog<String>(context:context,builder:(ctx)=>AlertDialog(title:const Text('管理员密钥'),
            content:TextFormField(initialValue:value,obscureText:true,autocorrect:false,enableSuggestions:false,onChanged:(v)=>value=v,decoration:const InputDecoration(hintText:'输入电脑端管理员密钥')),
            actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,value.trim()),child:const Text('保存'))]));
          if(result!=null&&mounted){await storage.write(key:'admin_key',value:result);if(mounted)setState(()=>adminKey.text=result);}
        }),
    ])),
    const SizedBox(height:20),
    Text('手机和电脑接入同一局域网。公网连接必须使用 HTTPS。',style:TextStyle(color:subtle,fontSize:12,height:1.5)),
    const SizedBox(height:20),
    Center(child:Text('MUSE · 开发测试版',style:TextStyle(color:subtle,fontSize:12))),
  ]);
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,toolbarHeight:54,title:Row(children:[Container(width:34,height:34,decoration:BoxDecoration(color:purple,borderRadius:BorderRadius.circular(10)),child:Icon(Icons.graphic_eq,color:Colors.white,size:22)),SizedBox(width:9),Text('MUSE',style:TextStyle(fontSize:23,fontWeight:FontWeight.w700,color:heading))]),
      actions:[IconButton(tooltip:'创作任务',onPressed:showTaskCenter,icon:Icon(Icons.list_alt,color:accent)),if(MediaQuery.viewInsetsOf(context).bottom>0) IconButton(tooltip:'收起键盘',onPressed:()=>FocusManager.instance.primaryFocus?.unfocus(),icon:Icon(Icons.keyboard_hide_outlined,color:accent)),IconButton(onPressed:(){ FocusManager.instance.primaryFocus?.unfocus(); setState(()=>tab=2); },icon:Icon(Icons.settings_outlined,color:accent))]),
    body:SafeArea(child:GestureDetector(behavior:HitTestBehavior.translucent,onTap:()=>FocusManager.instance.primaryFocus?.unfocus(),child:Column(children:[
      Expanded(child:IndexedStack(index:tab,children:[createPage(),worksPage(),settingsPage()])),
      if(!keyboardOpen&&(pending!=null||activeMusic>0) && tab!=0) InkWell(onTap:showTaskCenter,child:Padding(padding:EdgeInsets.symmetric(horizontal:20,vertical:6),child:Row(children:[MuseWave(),SizedBox(width:8),Expanded(child:Text(activeMusic>0?'$activeMusic 个音乐任务进行中':status,maxLines:1,overflow:TextOverflow.ellipsis)),Icon(Icons.chevron_right,color:accent)]))),
      if(!keyboardOpen&&playing!=null && works.any((w)=>w['file']==playing)) Padding(padding:const EdgeInsets.fromLTRB(16,4,16,4),child:panel(Row(children:[
        Expanded(child:InkWell(onTap:()=>showPlayer(works.firstWhere((w)=>w['file']==playing)),child:Row(children:[Icon(Icons.music_note,color:accent),SizedBox(width:8),Expanded(child:Text(works.firstWhere((w)=>w['file']==playing)['name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis))]))),
        StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>IconButton(onPressed:()=>play(works.firstWhere((w)=>w['file']==playing)),icon:Icon(s.data?.playing==true && s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle,color:accent)))
      ])))
    ]))),
    bottomNavigationBar:keyboardOpen?null:SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(16,3,16,5),
      child:Material(color:panelBg,borderRadius:BorderRadius.circular(23),elevation:0,
        child:Row(children:[
          for(final entry in [(Icons.auto_awesome_outlined,'创作'),(Icons.library_music_outlined,'作品'),(Icons.person_outline,'我的')].asMap().entries)
            Expanded(child:Semantics(button:true,selected:tab==entry.key,child:InkWell(
              borderRadius:BorderRadius.circular(20),onTap:(){ FocusManager.instance.primaryFocus?.unfocus(); setState(()=>tab=entry.key); },
              child:Padding(padding:const EdgeInsets.symmetric(vertical:9),child:Column(mainAxisSize:MainAxisSize.min,children:[
                Icon(entry.value.$1,size:24,color:tab==entry.key?accent:subtle),
                SizedBox(height:3),Text(entry.value.$2,style:TextStyle(fontSize:11,fontWeight:tab==entry.key?FontWeight.w600:FontWeight.w400,color:tab==entry.key?accent:subtle))
              ])))))
        ]))))); 
  @override void dispose(){ draftTimer?.cancel(); indexSub?.cancel(); durationSaveSub?.cancel(); currentTrack.dispose(); player.dispose(); search.dispose(); adminKey.dispose(); songName.dispose(); prompt.dispose();lyrics.dispose();custom.dispose();address.dispose();token.dispose();super.dispose(); }
}

class MuseWave extends StatefulWidget {
  const MuseWave({super.key});
  @override State<MuseWave> createState()=>_MuseWaveState();
}
class _MuseWaveState extends State<MuseWave> with SingleTickerProviderStateMixin {
  late final AnimationController anim=AnimationController(vsync:this,duration:const Duration(milliseconds:1500))..repeat();
  @override Widget build(BuildContext context)=>AnimatedBuilder(animation:anim,builder:(c,_)=>SizedBox(height:34,child:Row(mainAxisSize:MainAxisSize.min,children:List.generate(9,(i)=>Container(width:4,height:8+24*(0.5+0.5*math.sin(anim.value*math.pi*2+i*0.75)),margin:const EdgeInsets.symmetric(horizontal:2),decoration:BoxDecoration(color:purple.withValues(alpha:0.65+0.035*i),borderRadius:BorderRadius.circular(5)))))));
  @override void dispose(){anim.dispose();super.dispose();}
}
