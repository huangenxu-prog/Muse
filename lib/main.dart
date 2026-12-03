import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ace_api.dart';
import 'engine_settings.dart';
import 'muse_network.dart';
import 'hold_to_cancel.dart';
import 'creation_flow.dart';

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
class _StudioState extends State<Studio> with WidgetsBindingObserver {
  final songName = TextEditingController();
  final idea=TextEditingController();
  bool customCreation=false;
  int inspirationPage=0;
  String? creationGroup;
  final author=TextEditingController(), lyricTopic=TextEditingController(), lyricCustom=TextEditingController(), lyricOutput=TextEditingController();
  String lyricStyle='自动';
  int lyricDuration=60;
  bool showingSettings=false;
  static const developmentSettings=bool.fromEnvironment('MUSE_DEV_SETTINGS',defaultValue:true);
  String? completionId;
  bool get taskActive=>busy||submittingMusic||pending!=null||activeMusic>0;
  Map<String,dynamic>? get currentJob=>pending??musicJobs.where((j)=>!isTerminal(j)).firstOrNull;
  bool get appForeground=>WidgetsBinding.instance.lifecycleState==null||WidgetsBinding.instance.lifecycleState==AppLifecycleState.resumed;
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
    custom = TextEditingController(), address = TextEditingController(), remoteAddress=TextEditingController(),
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
  bool submittingMusic=false;
  Future<void> jobWrites=Future<void>.value();
  bool isTerminal(Map<String,dynamic> j)=>['succeeded','failed','cancelled','discarded'].contains(j['phase']);
  int get activeMusic=>musicJobs.where((j)=>!isTerminal(j)).length;
  bool ready = false, cancelling = false, taskViewOpen=false;
  final adminKey = TextEditingController();
  List<Map<String,dynamic>> works = [];
  int tab = 0, duration = 30;
  String style = '自动', voice = '自动', status = '', connection = '';
  String connectionState='unknown',connectedRoute='';
  bool probing=false;
  Timer? connectionTimer;
  String get serverAddress=>remoteAddress.text.trim().isNotEmpty?remoteAddress.text.trim():address.text.trim();
  String get connectionSignature=>jsonEncode([address.text.trim(),remoteAddress.text.trim(),token.text.trim()]);
  String? lastCheckedSignature;
  bool get connectionConfigured=>serverAddress.isNotEmpty;
  String? playing;
  bool instrumental = false, busy = false, checking = false, writingLyrics = false;
  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for(final c in [songName,author,prompt,lyrics,custom,lyricTopic,lyricCustom,lyricOutput,idea]) { c.addListener(scheduleDraft); }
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
    if(p!=null){
      await p.setString('draft',jsonEncode(draft()));
      await p.setString('author',author.text);
      await p.setString('idea_draft',idea.text);
      await p.setString('lyric_draft',jsonEncode({'topic':lyricTopic.text,'style':lyricStyle,'custom':lyricCustom.text,'duration':lyricDuration,'lyrics':lyricOutput.text}));
    }
  }
  Map<String,dynamic> draft()=>{'name':songName.text,'author':author.text,'prompt':prompt.text,'lyrics':lyrics.text,
    'custom':custom.text,'style':style,'duration':duration,'voice':voice,'instrumental':instrumental,'group_id':creationGroup};
  void applyDraft(Map<String,dynamic> d) {
    songName.text=d['name']?.toString()??'';
    if(d.containsKey('author'))author.text=d['author']?.toString()??'';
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
    creationGroup=d['group_id']?.toString();
  }
  Future<void> newDraft() async {
    if(busy || pending!=null) return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('开始新的创作？'),content:const Text('将清空当前草稿，不影响已保存的作品。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('取消')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('新建'))]));
    if(yes==true && mounted && !busy) { setState(()=>applyDraft({'author':author.text})); await saveDraft(); }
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
        prefs=p; works=list;
        final oldServer=p.getString('server')??'';
        final oldUri=Uri.tryParse(oldServer);
        final migrate=oldServer.isEmpty||(oldUri!=null&&(isMusePublic(oldUri)||isMuseLan(oldUri)||isLegacyMuseLan(oldUri)));
        address.text=migrateMuseLanAddress(p.getString('server_lan')??(migrate?museLanAddress:oldUri?.scheme=='http'?oldServer:''));
        remoteAddress.text=p.getString('server_public')??(migrate?musePublicAddress:oldUri?.scheme=='https'?oldServer:'');
        token.text=key; adminKey.text=admin; pending=job?['kind']=='lyrics'?job:null; musicJobs=records;
        try { final d=p.getString('draft'); if(d!=null) applyDraft(Map<String,dynamic>.from(jsonDecode(d) as Map)); } catch(_) {}
        if(author.text.isEmpty)author.text=p.getString('author')??'';
        idea.text=p.getString('idea_draft')??'';
        try{final raw=p.getString('lyric_draft');if(raw!=null){final d=jsonDecode(raw) as Map;lyricTopic.text=d['topic']?.toString()??'';lyricCustom.text=d['custom']?.toString()??'';lyricOutput.text=d['lyrics']?.toString()??'';final st=d['style'];if(lyricStyles.contains(st))lyricStyle=st as String;final du=d['duration'];if([15,30,60,120,180,300].contains(du))lyricDuration=du as int;}}catch(_){}
        completionId=p.getString('unseen_completion');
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
        final handoff=pending?['quick_music'];
        final deferredId=handoff is Map?handoff['id']:null;
        for(final j in musicJobs.where((j)=>!isTerminal(j)&&j['id']!=deferredId).toList()){unawaited(monitorMusic(j));}
        if(pending!=null)unawaited(resumePending());
        WidgetsBinding.instance.addPostFrameCallback((_)=>presentCompletion());
      }
    } catch (e) { if (mounted) { setState(() => ready = true); notify('读取设置失败：$e'); } }
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state){
    if(state==AppLifecycleState.resumed){unawaited(presentCompletion());if(showingSettings)unawaited(refreshConnection());}
    if(state==AppLifecycleState.paused||state==AppLifecycleState.inactive){draftTimer?.cancel();unawaited(saveDraft());}
  }
  void openSettings(){
    FocusManager.instance.primaryFocus?.unfocus();
    if(!mounted)return;
    setState(()=>showingSettings=true);
    unawaited(refreshConnection());
    connectionTimer?.cancel();connectionTimer=Timer.periodic(const Duration(seconds:20),(_){if(mounted&&showingSettings&&appForeground&&(lastCheckedSignature==null||lastCheckedSignature==connectionSignature))unawaited(refreshConnection());});
  }
  void closeSettings(){connectionTimer?.cancel();if(mounted)setState(()=>showingSettings=false);}
  void connectionEdited(String _){if(mounted)setState((){connectionState='unknown';connectedRoute='';connection='配置已修改，尚未检测';});}
  void notify(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
  Future<void> persist() async {
    if (!await (prefs ?? await SharedPreferences.getInstance()).setString('works', jsonEncode(works))) { throw Exception('无法保存作品记录'); }
  }
  String? get localTlsHost{
    final local=Uri.tryParse(address.text.trim());
    return local!=null&&local.scheme=='http'&&isPrivateHost(local.host)?local.host:null;
  }
  AceApi api({void Function(String)? onRoute})=>AceApi(serverAddress,key:token.text.trim(),lanHost:localTlsHost,onRoute:onRoute);
  AceApi jobApi(Map<String,dynamic> job){
    if(isLegacyWindowsJob(job))throw const FormatException('旧 Windows 服务器任务未迁移，请清除失效记录后重新创作');
    var endpoint=job['server'].toString();
    var host=job['lan_host']?.toString();
    // Migrate older pending records only for the explicitly known same MUSE server.
    final old=Uri.tryParse(endpoint);
    final current=Uri.tryParse(serverAddress);
    if(old!=null&&current!=null&&isMusePublic(current)&&(isMuseLan(old)||isMusePublic(old))){
      endpoint=serverAddress;host=localTlsHost;
    }
    return AceApi(endpoint,key:token.text.trim(),lanHost:host);
  }
  Future<void> saveConnection()async{
    final pp=prefs??await SharedPreferences.getInstance();
    await pp.setString('server',serverAddress);
    await pp.setString('server_lan',address.text.trim());
    await pp.setString('server_public',remoteAddress.text.trim());
    await storage.write(key:'api_key',value:token.text.trim());
  }
  Future<void> refreshConnection({bool save=false})async{
    if(!mounted||checking||probing)return;
    if(!connectionConfigured){setState((){connectionState='unknown';connection='未配置服务器';connectedRoute='';});return;}
    final signature=connectionSignature;
    setState((){probing=true;checking=save;connectionState='checking';connection='正在检测连接…';});
    AceApi? a;
    String route='';
    try{
      final local=address.text.trim(),remote=remoteAddress.text.trim();
      if(local.isNotEmpty){final u=Uri.parse(local);if(u.scheme!='http'||!isPrivateHost(u.host)||u.userInfo.isNotEmpty||u.hasQuery||u.hasFragment||(u.path.isNotEmpty&&u.path!='/'))throw const FormatException('内网地址应为私有 IPv4 HTTP 地址');}
      if(remote.isNotEmpty&&Uri.parse(remote).scheme!='https')throw const FormatException('外网地址必须使用 HTTPS');
      a=api(onRoute:(v)=>route=v);
      final info=await a.engineHealth();
      if(info['gateway']!=true||info['status']!='ok')throw const FormatException('不是可用的 MUSE 服务');
      if(!mounted||signature!=connectionSignature)return;
      if(save)await saveConnection();
      if(!mounted||signature!=connectionSignature)return;
      setState((){
        lastCheckedSignature=signature;connectionState='connected';
        connectedRoute=route=='lan'?'内网 HTTPS':route=='public'?'外网 HTTPS':remote.isNotEmpty?'HTTPS':'内网 HTTP';
        connection=save?'连接成功，设置已保存':'服务连接正常';
      });
    }catch(e){
      if(mounted&&signature==connectionSignature)setState((){lastCheckedSignature=signature;connectionState='error';connectedRoute='';connection='连接失败：$e';});
    }finally{a?.close();if(mounted)setState((){checking=false;probing=false;});}
  }
  Future<void> check()async{
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive)return;
    await refreshConnection(save:true);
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
    if(phase=='failed'&&mounted&&!taskViewOpen)notify(message);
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
  static const lyricStyles=['自动','抒情','治愈','伤感','励志','古风','浪漫','自定义'];
  Future<void> generateIdea() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive||!ready)return;
    final text=idea.text.trim();
    if(text.isEmpty){notify('先写下一点创作灵感');return;}
    final id=newRequestId();
    final snapshot=<String,dynamic>{'name':'','author':author.text.trim(),'prompt':text,'lyrics':'',
      'custom':'','style':'自动','duration':60,'voice':'自动','instrumental':false,'group_id':id};
    final quick=<String,dynamic>{'id':id,'submitted':false,'server':serverAddress,'lan_host':localTlsHost,
      'server_generation':museServerGeneration,'kind':'music','created':DateTime.now().toIso8601String(),
      'description':text,'name':text.characters.take(20).toString(),'author':author.text.trim(),'draft':snapshot,'group_id':id};
    await generateLyrics(quick:quick);
  }
  Future<void> generateLyrics({Map<String,dynamic>? quick}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive||!ready)return;
    if(quick==null&&lyricTopic.text.trim().isEmpty){notify('请输入创作主题');return;}
    if(quick==null&&lyricStyle=='自定义'&&lyricCustom.text.trim().isEmpty){notify('请输入歌词风格');return;}
    if(!connectionConfigured){openSettings();notify('请先设置服务器');return;}
    if(quick==null&&lyricOutput.text.trim().isNotEmpty){
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('重新生成歌词？'),content:const Text('成功后替换当前歌词，失败时保留原文。'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('重新生成'))]));
      if(yes!=true||!mounted||taskActive)return;
    }
    setState((){busy=true;writingLyrics=true;status='正在创作歌词…';});
    AceApi? a;
    try{
      a=api();
      final payload=<String,dynamic>{'prompt':quick?['description']??lyricTopic.text.trim(),'style':quick!=null?'':lyricStyle=='自定义'?lyricCustom.text.trim():lyricStyle=='自动'?'':lyricStyle,'duration':quick!=null?60:lyricDuration,'voice':'自动'};
      await saveConnection();
      final job=<String,dynamic>{'id':newRequestId(),'submitted':false,'server':serverAddress,'lan_host':localTlsHost,'server_generation':museServerGeneration,'kind':'lyrics','created':DateTime.now().toIso8601String(),'payload':payload,'description':payload['prompt'],'phase':'submitting','message':'正在提交任务…',if(quick!=null)'quick_music':quick};
      await savePending(job);
      if(mounted){setState((){});unawaited(showTask(job));}
      await submitIntent(a,job);
      if(mounted)await collect(a,job);
    }catch(e){
      if(e is AceRequestError&&[401,403,409,422,429].contains(e.code)&&pending?['submitted']==false){final job=pending;if(job!=null)await finishJob(job,'failed','歌词生成失败：$e');}
      if(mounted)setState(()=>status=pending==null?'歌词生成失败：$e':'任务已保留，可继续获取：$e');
      if(mounted&&pending==null&&!taskViewOpen)notify(status);
    }finally{a?.close();if(mounted)setState((){busy=false;writingLyrics=false;});}
  }
  Future<void> useLyrics()async{
    final value=lyricOutput.text.trim();
    if(value.isEmpty)return;
    if(taskActive){notify('请先结束当前任务');return;}
    if((lyrics.text.trim().isNotEmpty&&lyrics.text.trim()!=value)||(prompt.text.trim().isNotEmpty&&prompt.text.trim()!=lyricTopic.text.trim())){
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('为这首歌词谱曲？'),content:const Text('将继承歌词主题和时长，更新当前创作草稿；已保存的作品不受影响。'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('替换'))]));
      if(yes!=true||!mounted)return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if(mounted)setState((){previousLyrics=lyrics.text;lyrics.text=value;if(lyricTopic.text.trim().isNotEmpty)prompt.text=lyricTopic.text.trim();duration=lyricDuration;instrumental=false;creationGroup=null;customCreation=true;tab=0;showingSettings=false;});
    await saveDraft();
  }
  Future<void> generate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive||!ready)return;
    if (prompt.text.trim().isEmpty) { notify('请输入音乐描述'); return; }
    if (!instrumental && lyrics.text.trim().isEmpty) { notify('请输入或粘贴歌词，纯音乐请开启纯音乐开关'); return; }
    if (!connectionConfigured) { openSettings(); notify('请先设置服务器'); return; }
    if (selectedStyles.contains('自定义') && custom.text.trim().isEmpty) { notify('请输入自定义风格'); return; }
    setState(()=>submittingMusic=true);
    try {
      final description=prompt.text.trim();
      final payload=AceApi.payload(prompt:description,lyrics:lyrics.text,instrumental:instrumental,duration:duration,
        voice:{'自动':'自动','男声':'male vocals','女声':'female vocals','男女合唱':'male and female duet'}[voice]!,style:resolvedStyle);
      final job=<String,dynamic>{'id':newRequestId(),'submitted':false,'server':serverAddress,'lan_host':localTlsHost,'server_generation':museServerGeneration,'kind':'music',
        'created':DateTime.now().toIso8601String(),'description':description,'name':songName.text.trim().isEmpty?description.characters.take(20).toString():songName.text.trim(),
        'author':author.text.trim(),'payload':payload,'draft':draft(),'group_id':creationGroup??newRequestId(),'phase':'submitting','message':'正在提交任务…'};
      await saveConnection();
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
      a=jobApi(job);
      updateJob(job,'正在连接服务器…');
      await submitIntent(a,job);
      await collect(a,job);
    }catch(e){
      if(!isTerminal(job)){
        if(e is AceRequestError&&[401,403,409,422,429].contains(e.code)&&job['submitted']==false){await finishJob(job,'failed','生成失败：$e');}
        else updateJob(job,'任务已保留，可继续获取：$e',phase:'retry');
      }
      try{await saveMusicJobs();}catch(_){}
    }finally{a?.close();monitoring.remove(job);if(mounted)setState((){});}
  }
  Future<void> resumePending() async {
    final job = pending;
    if (!mounted || busy || job == null) return;
    setState(() { busy = true; writingLyrics=job['kind']=='lyrics'; status = '正在恢复创作任务…'; });
    AceApi? a;
    try {
      final handoff=job['quick_music'];
      if(handoff is Map){
        final existing=musicJobs.where((j)=>j['id']==handoff['id']).firstOrNull;
        if(existing!=null){
          await finishJob(job,'succeeded','歌词已生成');
          if(mounted&&!isTerminal(existing))unawaited(monitorMusic(existing));
          return;
        }
      }
      a = jobApi(job);
      await submitIntent(a,job);
      await collect(a,job);
    } catch(e) {
      if(e is AceRequestError&&[401,403,409,422,429].contains(e.code)&&job['submitted']==false)await finishJob(job,'failed','歌词生成失败：$e');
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
      if(job['quick_music'] is Map){
        final seed=job['quick_music'] as Map;
        final music=musicJobs.where((j)=>j['id']==seed['id']).firstOrNull??quickMusicJob(job,value);
        await savePending(music);
        await finishJob(job,'succeeded','歌词已生成');
        if(mounted&&!isTerminal(music))unawaited(monitorMusic(music));
        return;
      }
      lyricOutput.text=value;await saveDraft();await finishJob(job,'succeeded','歌词已生成');
      if(mounted&&!taskViewOpen)notify('歌词已生成');return;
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
      works.insert(0,{'name':job['name'] ?? description.characters.take(20).toString(),'author':job['author']??(job['draft'] is Map?job['draft']['author']:null)??'','file':name,
        'lyrics':payload['lyrics'],'style':payload['prompt'],'draft':job['draft'],'group_id':job['group_id']??job['id'],'created':DateTime.now().toIso8601String(),
        'duration':metas is Map ? (metas['duration'] ?? payload['audio_duration']) : payload['audio_duration']});
      await persist();
      saved++;
    }
    if (saved == 0) throw const FormatException('服务器没有返回可保存的音频');
    await persist();
    completionId=id;await prefs?.setString('unseen_completion',id);
    await finishJob(job,'succeeded','创作完成');
    if(mounted)unawaited(presentCompletion());
  }
  Map<String,dynamic>? resultWork(Map<String,dynamic> job){
    final id=(job['id']??'').toString().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'),'_');
    return works.where((w)=>w['file'].toString().startsWith('task_${id}_')).firstOrNull;
  }
  Future<void> presentCompletion()async{
    if(!mounted||!appForeground||taskViewOpen||completionId==null)return;
    final job=musicJobs.where((j)=>j['id']==completionId&&j['phase']=='succeeded').firstOrNull;
    if(job==null)return;
    await showTask(job);
  }
  Future<void> acknowledgeCompletion(String id)async{
    if(completionId==id){completionId=null;await prefs?.remove('unseen_completion');}
  }
  Future<void> showTask([Map<String,dynamic>? selected]) async {
    final original=selected??currentJob;
    if(taskViewOpen||!mounted||original==null||!appForeground)return;
    final started=DateTime.tryParse(original['created']?.toString()??'')??DateTime.now();
    String? displayedId;
    Map<String,dynamic>? audition,exportWork;
    bool continueMusic=false,viewLyrics=false;
    taskViewOpen=true;
    try{
      await showModalBottomSheet<void>(context:context,isScrollControlled:true,backgroundColor:pageBg,showDragHandle:true,builder:(ctx)=>SafeArea(
        child:StreamBuilder<int>(stream:Stream.periodic(const Duration(milliseconds:350),(v)=>v),builder:(c,s){
          final seed=original['quick_music'];
          final next=seed is Map&&pending!=original?musicJobs.where((j)=>j['id']==seed['id']).firstOrNull:null;
          final job=next??original;
          final lyricJob=job['kind']=='lyrics';
          final active=lyricJob?pending==job:!isTerminal(job);
          final success=job['phase']=='succeeded';
          final result=success&&!lyricJob?resultWork(job):null;
          if(result!=null)displayedId=job['id'].toString();
          final retry=active&&(lyricJob?!busy:job['phase']=='retry'&&!monitoring.contains(job));
          final cancelBusy=lyricJob?cancelling:cancellingMusic.contains(job);
          final message=lyricJob?status:(job['message']??'正在提交任务…').toString();
          return SingleChildScrollView(child:Padding(padding:const EdgeInsets.fromLTRB(24,4,24,22),child:AnimatedSwitcher(duration:const Duration(milliseconds:320),child:Column(
            key:ValueKey(active?'active':success?'success':'end'),mainAxisSize:MainAxisSize.min,children:[
            if(result!=null)SizedBox(width:190,height:190,child:_WorkCover(name:result['name'].toString(),author:authorLabel(result))) else Container(width:150,height:150,decoration:BoxDecoration(shape:BoxShape.circle,gradient:RadialGradient(colors:[const Color(0xffd5bcf5),tint,pageBg])),
              alignment:Alignment.center,child:active?const _CreationPulse():Icon(success?Icons.check_circle_rounded:Icons.info_outline,color:accent,size:68)),
            const SizedBox(height:14),
            Text(active?(lyricJob?'正在写歌词':'正在创作'):success?(lyricJob?'歌词生成完成':'你的新作品'):'任务结束',style:TextStyle(fontSize:25,fontWeight:FontWeight.w700,color:heading)),
            const SizedBox(height:12),
            if(active)...[
              Text(clock(DateTime.now().difference(started)),style:TextStyle(fontSize:30,fontWeight:FontWeight.w600,color:accent)),
              Text('已用时间',style:TextStyle(color:subtle,fontSize:12)),
              Padding(padding:const EdgeInsets.only(top:8),child:Text(message,textAlign:TextAlign.center,maxLines:4,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:13,color:muted))),
              if(seed is Map)...[
                const SizedBox(height:14),
                Text(lyricJob?'第一阶段 · 歌词创作':'第二阶段 · 音乐生成',style:TextStyle(color:accent,fontSize:13))
              ],
              const SizedBox(height:20),
              if(retry)SizedBox(width:double.infinity,child:OutlinedButton(onPressed:()=>lyricJob?resumePending():monitorMusic(job),child:const Text('继续获取结果'))),
              SizedBox(width:double.infinity,child:FilledButton(onPressed:()=>Navigator.pop(ctx),child:const Text('后台创作'))),
              const SizedBox(height:16),
              HoldToCancel(key:ValueKey(job['id']),enabled:!cancelBusy&&job['phase']!='saving'&&job['phase']!='cancelling'&&job['submitted']!=false,label:cancelBusy||job['phase']=='cancelling'?'正在取消…':'长按 5 秒取消创作',onCancel:(){if(lyricJob){if(pending==job)unawaited(cancelPending());}else{unawaited(cancelMusic(job));}}),
              if(retry&&(job['submitted']==true||isLegacyWindowsJob(job)))TextButton(onPressed:()=>lyricJob?discardMissing():discardMusicRecord(job),child:const Text('清除失效记录'))
            ]else if(result!=null)...[
              Text(result['name'].toString(),textAlign:TextAlign.center,style:TextStyle(fontSize:22,fontWeight:FontWeight.w600,color:heading)),
              const SizedBox(height:5),Text('${authorLabel(result)} · ${workDuration(result)}',style:TextStyle(color:muted)),
              const SizedBox(height:20),
              SizedBox(width:double.infinity,child:FilledButton.icon(onPressed:(){audition=result;Navigator.pop(ctx);},icon:const Icon(Icons.play_arrow_rounded),label:const Text('立即试听'))),
              Row(children:[Expanded(child:OutlinedButton.icon(onPressed:(){exportWork=result;Navigator.pop(ctx);},icon:const Icon(Icons.share_outlined),label:const Text('分享作品'))),const SizedBox(width:8),Expanded(child:OutlinedButton.icon(onPressed:(){exportWork=result;Navigator.pop(ctx);},icon:const Icon(Icons.download_outlined),label:const Text('导出歌曲')))]),
              TextButton(onPressed:(){continueMusic=true;Navigator.pop(ctx);},child:const Text('创作下一首'))
            ]else...[
              if(!success)Text(message,textAlign:TextAlign.center,maxLines:5,overflow:TextOverflow.ellipsis,style:TextStyle(color:muted)),
              const SizedBox(height:16),
              SizedBox(width:double.infinity,child:FilledButton(onPressed:(){if(success&&lyricJob)viewLyrics=true;Navigator.pop(ctx);},child:Text(success&&lyricJob?'查看歌词':'关闭')))
            ],
          ]))));
        })
      ));
    }finally{
      taskViewOpen=false;
      if(displayedId!=null)await acknowledgeCompletion(displayedId!);
    }
    if(!mounted)return;
    if(exportWork!=null){
      setState((){tab=1;showingSettings=false;});
      await action('share',exportWork!,context);
    }else if(audition!=null){
      final item=audition!;
      Navigator.of(context).popUntil((route)=>route.isFirst);
      search.clear();
      setState((){tab=1;showingSettings=false;});
      if(playing==item['file']&&!player.playing)unawaited(play(item));
      await showPlayer(item);
    }else if(continueMusic||viewLyrics){
      Navigator.of(context).popUntil((route)=>route.isFirst);
      setState((){tab=viewLyrics?2:0;customCreation=false;showingSettings=false;});
    }
    if(mounted&&completionId!=null&&displayedId==null)WidgetsBinding.instance.addPostFrameCallback((_)=>presentCompletion());
  }
  Future<void> cancelMusic(Map<String,dynamic> job)async{
    if(isTerminal(job)||cancellingMusic.contains(job))return;
    if(job['submitted']==false){notify('提交尚未确认，请先继续获取任务');return;}
    if(job['phase']=='saving'){notify('音乐已完成，正在保存作品');return;}
    if(!mounted||isTerminal(job)||job['phase']=='saving'||job['phase']=='cancelling'||!cancellingMusic.add(job))return;
    setState((){});AceApi? a;
    try{
      a=jobApi(job);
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
  Future<void> cancelPending() async {
    final job=pending;
    if(job==null || cancelling)return;
    if(job['submitted']==false){notify('提交结果尚未确认，请先继续获取任务');return;}
    if(!mounted||pending!=job||isTerminal(job)||job['phase']=='cancelling')return;
    setState(()=>cancelling=true);
    AceApi? a;
    try {
      a=jobApi(job);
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
    if(address.text.trim().isEmpty){notify('引擎管理仅限内网，请先设置内网地址');return;}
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
        sources.add(AudioSource.uri(Uri.file(file.path),tag:MediaItem(id:item['file'].toString(),title:item['name'].toString(),artist:authorLabel(item))));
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
        if(taskActive) { notify('请先结束当前任务'); return; }
        final d=w['draft']; if(d is! Map) { notify('此旧作品没有保存完整创作参数'); return; }
        setState(() { applyDraft(Map<String,dynamic>.from(d)); creationGroup=workGroup(w); songName.text=w['name'].toString(); customCreation=true; tab=0; }); await saveDraft();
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
  String authorLabel(Map<String,dynamic> w){final a=(w['author']??'').toString().trim();return a.isEmpty?'未署名':a;}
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
          const SizedBox(height:5),Text(authorLabel(item),style:TextStyle(fontSize:14,color:muted)),const SizedBox(height:14),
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
  Widget sectionLabel(String name,{Widget? trailing})=>Padding(padding:const EdgeInsets.only(bottom:8),child:Row(children:[Expanded(child:title(name)),if(trailing!=null)trailing]));
  Widget durationChoice(int value,ValueChanged<int> change)=>DropdownButtonHideUnderline(child:DropdownButton<int>(
    value:value,isExpanded:true,isDense:true,items:[15,30,60,120,180,300].map((v)=>DropdownMenuItem(value:v,child:Text(v<60?'$v 秒':'${v~/60} 分钟',style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600)))).toList(),
    onChanged:(v){if(v!=null)change(v);}));
  Widget primaryAction(String label,VoidCallback? tap)=>SizedBox(width:double.infinity,height:50,child:FilledButton.icon(onPressed:tap,icon:const Icon(Icons.auto_awesome,size:19),label:Text(label,style:const TextStyle(fontSize:16,fontWeight:FontWeight.w600))));
  static const inspirations=[
    [('一个人的深夜','安静、独处、释怀',Icons.nightlight_round,'写一首关于一个人深夜独处、安静释怀的歌，温柔而有故事感。'),
     ('写给某个人','思念、遗憾、告白',Icons.favorite_border,'写一首给心里那个重要的人，表达思念与未说出口的话。'),
     ('城市的记忆','故乡、街道、往事',Icons.location_city_outlined,'写一首关于故乡的街道、记忆和时光的歌。'),
     ('随心而唱','不设主题，自由创作',Icons.music_note_outlined,'写一首自由、轻松、有生活气息的歌。')],
    [('敬自己一杯','生活、成长、勇气',Icons.coffee_outlined,'写一首敬自己的歌，关于一路走来的不容易与勇气。'),
     ('今天很特别','生日、祝福、纪念',Icons.cake_outlined,'写一首温暖的祝福歌，纪念今天这个特别的日子。'),
     ('一路有你','友情、陪伴、感谢',Icons.people_outline,'写一首感谢朋友一路陪伴的歌。'),
     ('半生感悟','岁月、从容、释怀',Icons.spa_outlined,'写一首关于半生经历、从容和释怀的歌。')]
  ];
  Widget inspirationTile((String,String,IconData,String) item,int index){
    const backgrounds=[Color(0xffe9e2f5),Color(0xfff6e5ee),Color(0xffe5ece7),Color(0xfff4ebdd)];
    const tones=[Color(0xff624588),Color(0xffa65c83),Color(0xff557b65),Color(0xff927146)];
    final color=tones[index];
    return Material(color:backgrounds[index],borderRadius:BorderRadius.circular(18),child:InkWell(
      borderRadius:BorderRadius.circular(18),onTap:taskActive?null:(){
        idea.text=item.$4;FocusManager.instance.primaryFocus?.unfocus();
      },child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Icon(item.$3,color:color,size:24),const SizedBox(height:14),
        Text(item.$1,style:TextStyle(fontSize:16,fontWeight:FontWeight.w600,color:color)),
        const SizedBox(height:5),Text(item.$2,style:TextStyle(fontSize:12,color:color))
      ]))));
  }
  Widget ideaPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,
    padding:const EdgeInsets.fromLTRB(20,8,20,24),children:[
      const _MuseBanner(),
      const SizedBox(height:20),
      Text('把今天，写成一首歌。',style:TextStyle(fontSize:27,fontWeight:FontWeight.w700,color:heading,height:1.25)),
      const SizedBox(height:8),Text('每一种心情，都可以有自己的旋律。',style:TextStyle(fontSize:14,color:muted)),
      const SizedBox(height:24),
      Container(decoration:BoxDecoration(color:panelBg,borderRadius:BorderRadius.circular(22),border:Border.all(color:const Color(0xffe7def2))),
        padding:const EdgeInsets.fromLTRB(14,8,12,10),child:Column(children:[
          TextField(key:const ValueKey('idea-input'),controller:idea,enabled:!taskActive,minLines:2,maxLines:4,maxLength:500,
            onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),
            style:TextStyle(fontSize:16,height:1.5,color:ink),
            decoration:InputDecoration(hintText:'此刻，你想表达什么……',hintStyle:TextStyle(color:subtle,fontSize:16),filled:false,border:InputBorder.none,counterText:'')),
          Row(children:[Expanded(child:Text('一句话开始创作 · 1分钟',style:TextStyle(fontSize:12,color:muted))),
            ValueListenableBuilder<TextEditingValue>(valueListenable:idea,builder:(c,value,_)=>IconButton.filled(
              tooltip:'开始灵感创作',onPressed:taskActive||!ready||value.text.trim().isEmpty?null:generateIdea,
              style:IconButton.styleFrom(backgroundColor:accent,foregroundColor:Colors.white),icon:const Icon(Icons.arrow_upward_rounded)))])
        ])),
      if(taskActive)...[const SizedBox(height:12),primaryAction('查看创作进度',currentJob!=null?()=>showTask():null)],
      const SizedBox(height:22),
      Row(children:[Expanded(child:Text('寻找一点灵感',style:TextStyle(fontSize:19,fontWeight:FontWeight.w600,color:heading))),
        TextButton.icon(onPressed:()=>setState(()=>inspirationPage=(inspirationPage+1)%inspirations.length),icon:const Icon(Icons.refresh,size:16),label:const Text('换一组'))]),
      const SizedBox(height:6),
      for(var row=0;row<2;row++)...[
        Row(crossAxisAlignment:CrossAxisAlignment.start,children:[Expanded(child:inspirationTile(inspirations[inspirationPage][row*2],row*2)),const SizedBox(width:10),Expanded(child:inspirationTile(inspirations[inspirationPage][row*2+1],row*2+1))]),const SizedBox(height:10)
      ],
      const SizedBox(height:4),
      ListTile(contentPadding:const EdgeInsets.symmetric(horizontal:2),leading:Icon(Icons.tune,color:accent),title:Text('自定义创作',style:TextStyle(fontWeight:FontWeight.w600,color:heading)),
        trailing:const Icon(Icons.chevron_right),onTap:()=>setState(()=>customCreation=true)),
    ]);
  Widget createPage()=>customCreation?customPage():ideaPage();
  Widget customPage()=>Column(children:[
    Expanded(child:ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.fromLTRB(20,8,20,18),children:[
      Row(children:[IconButton(tooltip:'返回灵感创作',onPressed:()=>setState(()=>customCreation=false),icon:Icon(Icons.arrow_back_ios_new,size:18,color:accent)),Text('自定义创作',style:TextStyle(fontSize:22,fontWeight:FontWeight.w700,color:heading))]),const SizedBox(height:12),
      sectionLabel('音乐描述'),
      field(prompt,'描述想创作的音乐、情绪、场景、乐器…',lines:3,limit:500),
      const SizedBox(height:12),
      sectionLabel('音乐风格',trailing:Text('可多选',style:TextStyle(fontSize:12,color:subtle))),
      LayoutBuilder(builder:(context,c)=>Wrap(spacing:8,runSpacing:8,children:styles.map((v)=>SizedBox(width:(c.maxWidth-(c.maxWidth<310?16:24))/(c.maxWidth<310?3:4),child:choice(v,selectedStyles.contains(v),()=>setState(()=>toggleStyle(v))))).toList())),
      if(selectedStyles.contains('自定义'))...[
        const SizedBox(height:8),field(custom,'输入音乐风格',lines:1)
      ],
      const SizedBox(height:18),
      sectionLabel('歌词',trailing:Row(mainAxisSize:MainAxisSize.min,children:[Text('纯音乐',style:TextStyle(fontSize:13,color:muted)),const SizedBox(width:4),Switch(value:instrumental,onChanged:(v)=>setState((){instrumental=v;scheduleDraft();}))])),
      if(!instrumental)...[
        field(lyrics,'输入或粘贴歌词…',lines:5),
        ValueListenableBuilder<TextEditingValue>(valueListenable:lyrics,builder:(c,v,_)=>Wrap(alignment:WrapAlignment.end,children:[
          if(previousLyrics!=null)TextButton(onPressed:busy?null:(){setState((){final old=lyrics.text;lyrics.text=previousLyrics!;previousLyrics=old;});},child:const Text('撤销替换')),
          TextButton(onPressed:busy?null:editLyrics,child:const Text('全屏编辑')),
          if(v.text.isNotEmpty)TextButton(onPressed:busy?null:(){setState((){previousLyrics=lyrics.text;lyrics.clear();});},child:const Text('清空'))
        ]))
      ],
      const SizedBox(height:12),
      Row(children:[
        Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text('歌曲时长',style:TextStyle(fontSize:12,color:subtle)),const SizedBox(height:5),durationChoice(duration,(v)=>setState((){duration=v;scheduleDraft();}))]))),
        if(!instrumental)...[const SizedBox(width:10),Expanded(child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('演唱人声',style:TextStyle(fontSize:12,color:subtle)),const SizedBox(height:5),
          DropdownButtonHideUnderline(child:DropdownButton<String>(isExpanded:true,isDense:true,value:voice,items:['自动','男声','女声','男女合唱'].map((v)=>DropdownMenuItem(value:v,child:Text(v,style:const TextStyle(fontSize:14,fontWeight:FontWeight.w600)))).toList(),onChanged:(v)=>setState((){voice=v!;scheduleDraft();})))
        ])))]
      ]),
      const SizedBox(height:18),
      Row(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[sectionLabel('歌名'),field(songName,'歌曲名称',lines:1,limit:60)])),
        const SizedBox(width:10),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[sectionLabel('作者'),field(author,'你的名字',lines:1,limit:60)]))
      ]),
      Align(alignment:Alignment.centerRight,child:TextButton(onPressed:taskActive?null:newDraft,child:const Text('重置草稿')))
    ])),
    if(!keyboardOpen)Padding(padding:const EdgeInsets.fromLTRB(20,6,20,10),child:primaryAction(activeMusic>0?'正在创作':pending!=null||writingLyrics?'正在写歌词':submittingMusic?'正在提交…':'开始创作',
      activeMusic>0?()=>showTask():taskActive||!ready?null:generate)),
  ]);
  Widget lyricsPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.fromLTRB(20,12,20,24),children:[
    Text('AI 写歌词',style:TextStyle(fontSize:27,fontWeight:FontWeight.w700,color:heading)),const SizedBox(height:20),
    sectionLabel('创作主题'),field(lyricTopic,'想写一首关于什么的歌？',lines:3,limit:500),
    const SizedBox(height:12),sectionLabel('歌词风格'),
    LayoutBuilder(builder:(context,c){
      final columns=c.maxWidth<270?2:4;
      final width=(c.maxWidth-8*(columns-1))/columns;
      return Wrap(spacing:8,runSpacing:8,children:lyricStyles.map((v)=>SizedBox(width:width,child:choice(v,lyricStyle==v,taskActive?null:()=>setState((){lyricStyle=v;scheduleDraft();})))).toList());
    }),
    if(lyricStyle=='自定义')...[
      const SizedBox(height:8),field(lyricCustom,'输入歌词风格',lines:1)
    ],
    const SizedBox(height:16),
    panel(Row(children:[Expanded(child:title('歌词长度')),SizedBox(width:112,child:durationChoice(lyricDuration,(v){if(!taskActive)setState((){lyricDuration=v;scheduleDraft();});}))])),
    const SizedBox(height:16),
    primaryAction(pending!=null?'正在写歌词':activeMusic>0?'音乐创作中':writingLyrics?'正在提交…':'生成歌词',pending!=null?()=>showTask():taskActive||!ready?null:()=>generateLyrics()),
    const SizedBox(height:22),
    ValueListenableBuilder<TextEditingValue>(valueListenable:lyricOutput,builder:(c,v,_)=>Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      sectionLabel('歌词正文',trailing:IconButton(tooltip:'复制歌词',onPressed:v.text.trim().isEmpty?null:()async{await Clipboard.setData(ClipboardData(text:v.text));if(mounted)notify('歌词已复制');},icon:Icon(Icons.copy_outlined,color:muted,size:20))),
      field(lyricOutput,'生成的歌词将在这里显示，也可直接编辑。',lines:9),
      const SizedBox(height:14),
      SizedBox(width:double.infinity,child:OutlinedButton(onPressed:v.text.trim().isEmpty||writingLyrics?null:useLyrics,child:const Text('为这首歌词谱曲')))
    ]))
  ]);
  String workDuration(Map<String,dynamic> w){final n=w['duration'];return n is num&&n.isFinite&&n>=0?clock(Duration(seconds:n.round())):'—';}
  bool isInstrumentalWork(Map<String,dynamic> w){final t=(w['lyrics']??'').toString().trim().toLowerCase();return t.isEmpty||t=='[instrumental]'||t=='[inst]';}
  Future<void> versionAction(Map<String,dynamic> w,String type)async{
    if(taskActive){notify('请先结束当前任务');return;}
    final old=w['draft'];
    if(old is! Map){notify('旧作品没有保存完整创作参数');return;}
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('创作新的版本'),content:const Text('将使用这首作品的创作参数，替换当前编辑草稿。原作品不会被覆盖。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('继续'))]));
    if(yes!=true||!mounted||taskActive)return;
    setState((){applyDraft(Map<String,dynamic>.from(old));creationGroup=workGroup(w);songName.text=w['name'].toString();tab=0;customCreation=true;});
    await saveDraft();
    if(!mounted||taskActive)return;
    if(type=='lyrics'){await editLyrics();return;}
    if(type=='voice'){
      final value=await showModalBottomSheet<String>(context:context,builder:(c)=>SafeArea(child:Column(mainAxisSize:MainAxisSize.min,children:[
        const ListTile(title:Text('换个声音')),for(final v in ['自动','男声','女声','男女合唱','纯音乐'])ListTile(title:Text(v),onTap:()=>Navigator.pop(c,v))
      ])));
      if(value!=null&&mounted){setState((){instrumental=value=='纯音乐';if(!instrumental)voice=value;});await saveDraft();}
    }else if(type=='style'){
      final value=await showModalBottomSheet<String>(context:context,builder:(c)=>SafeArea(child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[
        const ListTile(title:Text('换种风格')),for(final v in styles.where((v)=>v!='自定义'))ListTile(title:Text(v),onTap:()=>Navigator.pop(c,v))
      ]))));
      if(value!=null&&mounted){setState(()=>style=value);await saveDraft();}
    }else if(type=='again'){await generate();}
  }
  Future<void> workDetails(Map<String,dynamic> w)async{
    String? selected;
    await showModalBottomSheet<void>(context:context,isScrollControlled:true,backgroundColor:pageBg,showDragHandle:true,builder:(c)=>SafeArea(child:Padding(
      padding:const EdgeInsets.fromLTRB(20,0,20,22),child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
        panel(Row(children:[SizedBox(width:86,height:86,child:_WorkCover(name:w['name'].toString(),author:authorLabel(w),compact:true)),const SizedBox(width:12),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(w['name'].toString(),style:TextStyle(fontSize:20,fontWeight:FontWeight.w700,color:heading)),const SizedBox(height:4),Text(workVersion(w)+' · '+workDuration(w),style:TextStyle(color:muted,fontSize:12)),Text(authorLabel(w),style:TextStyle(color:muted,fontSize:12))
        ])),IconButton.filled(onPressed:(){selected='detail';Navigator.pop(c);},icon:const Icon(Icons.play_arrow_rounded))])),
        const SizedBox(height:20),Text('换一种感觉，重新演绎',style:TextStyle(fontSize:18,fontWeight:FontWeight.w600,color:heading)),const SizedBox(height:12),
        for(final pair in [[('换个声音','voice',Icons.mic_none),('换种风格','style',Icons.music_note_outlined)],[('修改歌词','lyrics',Icons.edit_note),('再生成一版','again',Icons.refresh)]])...[
          Row(children:[for(var i=0;i<pair.length;i++)...[
            if(i>0)const SizedBox(width:8),
            Expanded(child:OutlinedButton.icon(onPressed:taskActive||w['draft'] is! Map?null:(){selected=pair[i].$2;Navigator.pop(c);},icon:Icon(pair[i].$3,size:18),label:Text(pair[i].$1)))
          ]]),const SizedBox(height:8)
        ],
        Row(children:[Expanded(child:FilledButton.icon(onPressed:(){selected='share';Navigator.pop(c);},icon:const Icon(Icons.share_outlined),label:const Text('分享作品'))),const SizedBox(width:8),Expanded(child:OutlinedButton.icon(onPressed:(){selected='share';Navigator.pop(c);},icon:const Icon(Icons.download_outlined),label:const Text('导出歌曲')))])
      ])))));
    if(!mounted||selected==null)return;
    if(['voice','style','lyrics','again'].contains(selected)){await versionAction(w,selected!);}
    else{await action(selected!,w,context);}
  }
  Widget workRow(Map<String,dynamic> w,{bool grouped=false})=>Row(children:[
    SizedBox(width:48,height:48,child:_WorkCover(name:w['name'].toString(),author:authorLabel(w),compact:true)),
    const SizedBox(width:12),Expanded(child:InkWell(onTap:()=>workDetails(w),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(grouped?workVersion(w):w['name'].toString(),maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(fontWeight:FontWeight.w600,color:heading)),
      Text((grouped?authorLabel(w):workVersion(w))+' · '+workDuration(w),style:TextStyle(fontSize:12,color:muted))]))),
    StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>IconButton(onPressed:()=>play(w),icon:Icon(playing==w['file']&&s.data?.playing==true&&s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle,color:accent,size:30))),
    Builder(builder:(anchor)=>PopupMenuButton<String>(onSelected:(a)=>a=='versions'?workDetails(w):action(a,w,anchor),itemBuilder:(c)=>const [
      PopupMenuItem(value:'versions',child:Text('作品详情')),PopupMenuItem(value:'detail',child:Text('播放与歌词')),PopupMenuItem(value:'recreate',child:Text('再次创作')),PopupMenuItem(value:'share',child:Text('分享 / 导出音频')),PopupMenuItem(value:'lyrics',child:Text('导出歌词')),PopupMenuItem(value:'rename',child:Text('重命名')),PopupMenuItem(value:'delete',child:Text('删除作品'))]))
  ]);
  Widget worksPage(){
    final groups=groupedWorks(works,search.text);
    return ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
      Row(children:[Expanded(child:Text('我的作品',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:heading))),Text(works.length.toString()+' 首',style:TextStyle(color:muted,fontSize:13))]),
      const SizedBox(height:16),
      TextField(controller:search,textInputAction:TextInputAction.search,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),decoration:InputDecoration(prefixIcon:const Icon(Icons.search),hintText:'搜索歌曲名称',suffixIcon:search.text.isEmpty?null:IconButton(onPressed:search.clear,icon:const Icon(Icons.close)))),
      const SizedBox(height:12),
      if(works.isEmpty)panel(Padding(padding:const EdgeInsets.symmetric(vertical:24),child:Column(children:[Icon(Icons.library_music_outlined,size:44,color:muted),const SizedBox(height:12),const Text('还没有作品'),TextButton(onPressed:()=>setState((){tab=0;customCreation=false;}),child:const Text('创作第一首音乐'))]))),
      if(works.isNotEmpty&&groups.isEmpty)panel(const Text('没有找到匹配的作品')),
      for(final group in groups)Padding(padding:const EdgeInsets.only(bottom:12),child:panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        if(group.length>1)...[
          Text(group.last['name'].toString(),style:TextStyle(fontSize:20,fontWeight:FontWeight.w700,color:heading)),
          const SizedBox(height:4),Text('同一份灵感 · '+group.length.toString()+' 种演绎',style:TextStyle(color:muted,fontSize:12)),const SizedBox(height:8)
        ],
        for(var i=0;i<group.length;i++)...[if(i>0)const Divider(height:20),workRow(group[i],grouped:group.length>1)],
        if(group.length>1)SizedBox(width:double.infinity,child:OutlinedButton.icon(onPressed:taskActive?null:()=>versionAction(group.first,'edit'),icon:const Icon(Icons.add),label:const Text('创作新的版本')))
      ])))
    ]);
  }
  Widget settingsPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
    Text('设置',style:TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:ink)),
    const SizedBox(height:22),
    Text('服务器连接',style:TextStyle(fontSize:13,fontWeight:FontWeight.w600,color:muted)),
    const SizedBox(height:8),
    panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[
        Container(width:42,height:42,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(13)),child:Icon(Icons.dns_outlined,color:accent)),
        const SizedBox(width:12),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('服务器连接',style:TextStyle(color:heading,fontSize:16,fontWeight:FontWeight.w600)),
          const SizedBox(height:4),
          Row(children:[
            Container(width:8,height:8,decoration:BoxDecoration(shape:BoxShape.circle,color:connectionState=='connected'?const Color(0xff329568):connectionState=='error'?Colors.red:connectionState=='checking'?Colors.orange:subtle)),
            const SizedBox(width:6),
            Expanded(child:Text(connectionState=='connected'?'已连接 · $connectedRoute':connectionState=='error'?'连接失败':connectionState=='checking'?'正在连接':'未检测',style:TextStyle(fontSize:12,color:muted)))
          ])
        ])),
        IconButton(tooltip:'刷新连接状态',onPressed:probing||checking?null:()=>refreshConnection(),icon:Icon(Icons.refresh,color:accent))
      ]),
      const Divider(height:24),
      TextField(controller:address,onChanged:connectionEdited,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!taskActive&&!checking,keyboardType:TextInputType.url,autocorrect:false,
        decoration:const InputDecoration(labelText:'内网地址',hintText:'http://192.168.1.108:8001',prefixIcon:Icon(Icons.wifi))),
      const Divider(height:18),
      TextField(controller:remoteAddress,onChanged:connectionEdited,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!taskActive&&!checking,keyboardType:TextInputType.url,autocorrect:false,
        decoration:const InputDecoration(labelText:'外网地址',hintText:'https://39.174.168.96:8443',prefixIcon:Icon(Icons.public))),
      const Divider(height:18),
      TextField(controller:token,onChanged:connectionEdited,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!taskActive&&!checking,obscureText:true,autocorrect:false,enableSuggestions:false,
        decoration:const InputDecoration(labelText:'API Key',prefixIcon:Icon(Icons.key_outlined))),
      const SizedBox(height:12),
      SizedBox(width:double.infinity,child:FilledButton(onPressed:taskActive||checking||probing?null:check,child:Text(checking?'连接中…':'连接并保存'))),
      if(connection.isNotEmpty)Padding(padding:const EdgeInsets.only(top:8),child:Text(connection,style:TextStyle(color:muted,fontSize:12))),
    ])),
    const SizedBox(height:20),
    Text('开发管理',style:TextStyle(fontSize:13,fontWeight:FontWeight.w600,color:muted)),
    const SizedBox(height:8),
    panel(Column(children:[
      ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.tune_rounded,color:purple),
        title:const Text('引擎管理',style:TextStyle(fontWeight:FontWeight.w600)),
        subtitle:const Text('仅限可信内网 · 音乐、歌词模型及运行参数'),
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
    Text('已配置的 MUSE HTTPS 服务会自动选择内网或外网连接。仅配置内网 HTTP 时，请在可信 Wi-Fi 下使用。',style:TextStyle(color:subtle,fontSize:12,height:1.5)),
    const SizedBox(height:20),
    Center(child:Text('MUSE · 开发测试版',style:TextStyle(color:subtle,fontSize:12))),
  ]);
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,toolbarHeight:54,leading:showingSettings?IconButton(tooltip:'返回',onPressed:closeSettings,icon:const Icon(Icons.arrow_back_ios_new)):null,title:Row(children:[Container(width:34,height:34,decoration:BoxDecoration(color:purple,borderRadius:BorderRadius.circular(10)),child:Icon(Icons.graphic_eq,color:Colors.white,size:22)),SizedBox(width:9),Text('MUSE',style:TextStyle(fontSize:23,fontWeight:FontWeight.w700,color:heading))]),
      actions:[if(keyboardOpen)IconButton(tooltip:'收起键盘',onPressed:()=>FocusManager.instance.primaryFocus?.unfocus(),icon:Icon(Icons.keyboard_hide_outlined,color:accent)),if(developmentSettings&&!showingSettings)IconButton(tooltip:'设置',onPressed:openSettings,icon:Icon(Icons.settings_outlined,color:accent))]),
    body:SafeArea(child:GestureDetector(behavior:HitTestBehavior.translucent,onTap:()=>FocusManager.instance.primaryFocus?.unfocus(),child:Column(children:[
      Expanded(child:showingSettings?settingsPage():IndexedStack(index:tab,children:[createPage(),worksPage(),lyricsPage()])),
      if(!showingSettings&&tab==1&&!keyboardOpen&&playing!=null && works.any((w)=>w['file']==playing)) Padding(padding:const EdgeInsets.fromLTRB(16,4,16,4),child:panel(Row(children:[
        Expanded(child:InkWell(onTap:()=>showPlayer(works.firstWhere((w)=>w['file']==playing)),child:Row(children:[Icon(Icons.music_note,color:accent),SizedBox(width:8),Expanded(child:Text(works.firstWhere((w)=>w['file']==playing)['name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis))]))),
        StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>IconButton(onPressed:()=>play(works.firstWhere((w)=>w['file']==playing)),icon:Icon(s.data?.playing==true && s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle,color:accent)))
      ])))
    ]))),
    bottomNavigationBar:keyboardOpen||showingSettings?null:SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(16,3,16,5),
      child:Material(color:panelBg,borderRadius:BorderRadius.circular(23),elevation:0,
        child:Row(children:[
          for(final entry in [(Icons.auto_awesome_outlined,'创作'),(Icons.library_music_outlined,'作品'),(Icons.edit_note_rounded,'AI 写歌词')].asMap().entries)
            Expanded(child:Semantics(button:true,selected:tab==entry.key,child:InkWell(
              borderRadius:BorderRadius.circular(20),onTap:(){ FocusManager.instance.primaryFocus?.unfocus(); setState(()=>tab=entry.key); },
              child:Padding(padding:const EdgeInsets.symmetric(vertical:9),child:Column(mainAxisSize:MainAxisSize.min,children:[
                Icon(entry.value.$1,size:24,color:tab==entry.key?accent:subtle),
                SizedBox(height:3),Text(entry.value.$2,style:TextStyle(fontSize:11,fontWeight:tab==entry.key?FontWeight.w600:FontWeight.w400,color:tab==entry.key?accent:subtle))
              ])))))
        ]))))); 
  @override void dispose(){ WidgetsBinding.instance.removeObserver(this); connectionTimer?.cancel(); remoteAddress.dispose(); draftTimer?.cancel(); author.dispose();lyricTopic.dispose();lyricCustom.dispose();lyricOutput.dispose(); indexSub?.cancel(); durationSaveSub?.cancel(); currentTrack.dispose(); player.dispose(); search.dispose(); adminKey.dispose(); songName.dispose(); idea.dispose(); prompt.dispose();lyrics.dispose();custom.dispose();address.dispose();token.dispose();super.dispose(); }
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

class _MuseBanner extends StatelessWidget{
  const _MuseBanner();
  @override Widget build(BuildContext context)=>ClipRRect(borderRadius:BorderRadius.circular(22),child:AspectRatio(aspectRatio:2.36,child:Stack(fit:StackFit.expand,children:[
    const CustomPaint(painter:_BannerArt()),
    Align(alignment:Alignment.centerLeft,child:Padding(padding:const EdgeInsets.symmetric(horizontal:18),child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('MUSE STUDIO',style:TextStyle(color:Color(0xffdcc4ff),fontSize:10,letterSpacing:2.6,fontWeight:FontWeight.w600)),
      const SizedBox(height:8),
      const Text('让灵感成为音乐',style:TextStyle(color:Colors.white,fontSize:22,fontWeight:FontWeight.w700)),
      const SizedBox(height:6),
      const Text('属于你的 AI 音乐工作室',style:TextStyle(color:Color(0xffead9ff),fontSize:11)),
    ])))
  ])));
}
class _BannerArt extends CustomPainter{
  const _BannerArt();
  @override void paint(Canvas canvas,Size size){
    final w=size.width,h=size.height;
    final rect=Offset.zero&size;
    canvas.drawRect(rect,Paint()..shader=const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xff29144f),Color(0xff6c3ab6),Color(0xffa77aed)]).createShader(rect));
    for(var i=0;i<14;i++){
      final y=h*(.55+i*.033);
      final path=Path()..moveTo(-10,y)..cubicTo(w*.28,y-h*.6,w*.48,y+h*.35,w*.65,y-h*.05)..cubicTo(w*.82,y-h*.5,w*.94,y+h*.2,w+10,y-h*.18);
      canvas.drawPath(path,Paint()..color=const Color(0xffd8b9ff).withValues(alpha:.16)..style=PaintingStyle.stroke..strokeWidth=1);
    }
    final center=Offset(w*.8,h*.49),r=h*.39;
    canvas.drawCircle(center,r*1.24,Paint()..shader=RadialGradient(colors:[const Color(0xffdabfff).withValues(alpha:.42),Colors.transparent]).createShader(Rect.fromCircle(center:center,radius:r*1.24)));
    canvas.drawCircle(center,r,Paint()..shader=const RadialGradient(colors:[Color(0xffcebbfc),Color(0xff9865df),Color(0xff392064)]).createShader(Rect.fromCircle(center:center,radius:r)));
    for(var i=1;i<9;i++){canvas.drawCircle(center,r*i/9,Paint()..color=Colors.white.withValues(alpha:.24)..style=PaintingStyle.stroke..strokeWidth=.8);}
    canvas.drawCircle(center,r*.21,Paint()..color=const Color(0xffe3d1ff));
    canvas.drawCircle(center,r*.055,Paint()..color=const Color(0xff4a267c));
    for(final point in [Offset(w*.61,h*.18),Offset(w*.94,h*.12),Offset(w*.62,h*.82),Offset(w*.95,h*.87)]){
      final p=Paint()..color=const Color(0xffead9ff)..strokeWidth=1.4..strokeCap=StrokeCap.round;
      canvas.drawLine(point-const Offset(4,0),point+const Offset(4,0),p);canvas.drawLine(point-const Offset(0,4),point+const Offset(0,4),p);
    }
  }
  @override bool shouldRepaint(covariant _BannerArt oldDelegate)=>false;
}
class _CreationPulse extends StatefulWidget{
  const _CreationPulse();
  @override State<_CreationPulse> createState()=>_CreationPulseState();
}
class _CreationPulseState extends State<_CreationPulse> with SingleTickerProviderStateMixin{
  late final AnimationController animation=AnimationController(vsync:this,duration:const Duration(milliseconds:1900))..repeat();
  @override Widget build(BuildContext context)=>AnimatedBuilder(animation:animation,child:const MuseWave(),builder:(c,child)=>Stack(alignment:Alignment.center,children:[
    for(var i=0;i<3;i++)Builder(builder:(_){final f=(animation.value+i/3)%1;return Container(width:70+75*f,height:70+75*f,decoration:BoxDecoration(shape:BoxShape.circle,border:Border.all(color:purple.withValues(alpha:(1-f)*.28),width:1.5)));}),
    Container(width:84,height:84,alignment:Alignment.center,decoration:BoxDecoration(shape:BoxShape.circle,color:Colors.white.withValues(alpha:.65)),child:child)
  ]));
  @override void dispose(){animation.dispose();super.dispose();}
}

class _WorkCover extends StatelessWidget{
  final String name,author;
  final bool compact;
  const _WorkCover({required this.name,required this.author,this.compact=false});
  @override Widget build(BuildContext context)=>ClipRRect(borderRadius:BorderRadius.circular(compact?10:15),child:Stack(fit:StackFit.expand,children:[
    const CustomPaint(painter:_WorkCoverArt()),
    if(!compact)Padding(padding:const EdgeInsets.all(14),child:Column(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[
      const Text('MUSE',style:TextStyle(color:Color(0xffe0d3ee),fontSize:10,letterSpacing:4)),
      Text(name,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.white,fontSize:21,fontWeight:FontWeight.w500,letterSpacing:2)),
      Text('$author · AI 辅助创作',textAlign:TextAlign.center,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Color(0xffe0d3ee),fontSize:10))
    ]))
  ]));
}
class _WorkCoverArt extends CustomPainter{
  const _WorkCoverArt();
  @override void paint(Canvas canvas,Size size){
    final w=size.width,h=size.height,rect=Offset.zero&size;
    canvas.drawRect(rect,Paint()..shader=const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xff282039),Color(0xff88739f)]).createShader(rect));
    canvas.drawCircle(Offset(w*.74,h*.24),w*.11,Paint()..color=const Color(0xffd8cec1));
    canvas.drawPath(Path()..moveTo(0,h*.64)..lineTo(w*.25,h*.40)..lineTo(w*.49,h*.67)..lineTo(w*.73,h*.46)..lineTo(w,h*.67)..lineTo(w,h)..lineTo(0,h)..close(),Paint()..color=const Color(0xff54465f));
    canvas.drawPath(Path()..moveTo(0,h*.79)..lineTo(w*.30,h*.62)..lineTo(w*.60,h*.86)..lineTo(w*.83,h*.70)..lineTo(w,h*.82)..lineTo(w,h)..lineTo(0,h)..close(),Paint()..color=const Color(0xff342943));
  }
  @override bool shouldRepaint(covariant _WorkCoverArt oldDelegate)=>false;
}
