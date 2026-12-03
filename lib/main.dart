import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoSwitch;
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
import 'prompt_templates.dart';
import 'muse_media.dart';
import 'dart:ui' as ui;

const purple = Color(0xff6e48c2);
const pale = Color(0xfff5f4fa);
const _dialogHeading=Color(0xff39216b);
const _dialogMuted=Color(0xff8064a5);
final _museNavigation=_MuseNavigation();
class _MuseNavigation extends NavigatorObserver {
  VoidCallback? onReturnHome;
  @override void didPop(Route<dynamic> route,Route<dynamic>? previousRoute){
    super.didPop(route,previousRoute);
    if(previousRoute?.isFirst==true)WidgetsBinding.instance.addPostFrameCallback((_)=>onReturnHome?.call());
  }
}
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(androidNotificationChannelId:'com.museai.muse.playback',
    androidNotificationChannelName:'MUSE 音乐播放',androidNotificationOngoing:true);
  runApp(const MuseApp());
}
ThemeData museTheme({String? fontFamily})=>ThemeData(
  useMaterial3:true,colorScheme:ColorScheme.fromSeed(seedColor:purple),
  fontFamily:fontFamily,scaffoldBackgroundColor:pale,
  inputDecorationTheme:InputDecorationTheme(filled:true,fillColor:Colors.white,
    border:OutlineInputBorder(borderRadius:BorderRadius.circular(16),borderSide:BorderSide.none)),
  cardTheme:const CardThemeData(color:Colors.white,elevation:0),
  dialogTheme:DialogThemeData(backgroundColor:Colors.white,surfaceTintColor:Colors.transparent,elevation:0,
    shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(26)),
    titleTextStyle:const TextStyle(color:_dialogHeading,fontSize:20,fontWeight:FontWeight.w600),
    contentTextStyle:const TextStyle(color:_dialogMuted,fontSize:15,height:1.55),
    actionsPadding:const EdgeInsets.fromLTRB(20,0,20,16)),
  bottomSheetTheme:const BottomSheetThemeData(backgroundColor:pale,surfaceTintColor:Colors.transparent,
    modalBackgroundColor:pale,showDragHandle:true,dragHandleColor:Color(0xffc6b8d8),
    shape:RoundedRectangleBorder(borderRadius:BorderRadius.vertical(top:Radius.circular(26)))),
  popupMenuTheme:PopupMenuThemeData(color:Colors.white,surfaceTintColor:Colors.transparent,
    elevation:3,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16)),
    textStyle:const TextStyle(color:_dialogHeading,fontSize:15)),
  snackBarTheme:SnackBarThemeData(behavior:SnackBarBehavior.floating,backgroundColor:const Color(0xff4e3973),
    contentTextStyle:const TextStyle(color:Colors.white,fontSize:14,height:1.35),
    actionTextColor:const Color(0xffe4ceff),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16))));
class MuseApp extends StatelessWidget {
  const MuseApp({super.key});
  @override Widget build(BuildContext context)=>MaterialApp(
    title:'MUSE',debugShowCheckedModeBanner:false,themeMode:ThemeMode.light,
    theme:museTheme(),navigatorObservers:[_museNavigation],home:const Studio());
}
class Studio extends StatefulWidget {
  const Studio({super.key});
  @override State<Studio> createState() => _StudioState();
}
class _StudioState extends State<Studio> with WidgetsBindingObserver {
  final songName = TextEditingController();
  final idea=TextEditingController();
  bool customCreation=false;
  bool templateMode=true,loadingTemplates=false,preparingTemplate=false,lyricsToDraft=false,showLyricTags=false;
  String? templateId;
  String templateStatus='', composedTopic='', composedId='', chineseDescription='';
  String lyricEmotion='自动';
  final themeTopic=TextEditingController();
  List<PromptTemplate> templates=[];
  Map<String,dynamic>? freeDraft,templateDraft;
  List<Map<String,dynamic>> lyricHistory=[];
  Map<String,dynamic>? lastFailure;
  List<PromptTemplate> get availableTemplates=>templates;
  PromptTemplate? get selectedTemplate=>templates.where((t)=>t['id']==templateId).firstOrNull;
  String get templateTitle=>selectedTemplate==null?'选择创作模板':templateName(selectedTemplate!);
  String get selectedTemplateStyle=>selectedTemplate==null?'':templateTitle;
  bool get composing=>preparingTemplate||loadingTemplates;
  int inspirationPage=0;
  String? creationGroup;
  final author=TextEditingController(), lyricTopic=TextEditingController(), lyricCustom=TextEditingController(), lyricOutput=TextEditingController();
  String lyricStyle='自动',lyricTitle='',lyricRecordId='';
  bool lyricResultOpen=false;
  int lyricDuration=180;
  bool showingSettings=false;
  static const developmentSettings=bool.fromEnvironment('MUSE_DEV_SETTINGS',defaultValue:true);
  String? completionId,lyricCompletionId;
  bool presentingLyricCompletion=false;
  bool get taskActive=>preparingTemplate||busy||submittingMusic||pending!=null||activeMusic>0;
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
  bool aiLyricsSelected=false;
  bool inlineLyricStarting=false;
  String inlineLyricNote='';
  bool get inlineDraftWriting=>inlineLyricStarting||(pending?['inline_draft']==true&&!isTerminal(pending!));
  bool get inlineDraftRetry=>pending?['inline_draft']==true&&pending?['phase']=='retry'&&!busy;
  final prompt = TextEditingController(), lyrics = TextEditingController(),
    custom = TextEditingController(), address = TextEditingController(), remoteAddress=TextEditingController(),
    token = TextEditingController();
  final storage = const FlutterSecureStorage();
  final player = AudioPlayer();
  SharedPreferences? prefs;
  Color get ink=>const Color(0xff302044);
  Color get heading=>const Color(0xff3b246a);
  Color get muted=>const Color(0xff8063a8);
  Color get subtle=>const Color(0xff9686aa);
  Color get tint=>const Color(0xffece5f5);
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
    _museNavigation.onReturnHome=presentPendingResults;
    for(final c in [songName,author,prompt,lyrics,custom,lyricTopic,lyricCustom,lyricOutput,idea,themeTopic]) { c.addListener(scheduleDraft); }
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
      await p.setString('mode_drafts',jsonEncode({'free':templateMode?freeDraft:draft(),'template':templateMode?draft():templateDraft}));
      await p.setString('lyric_history',jsonEncode(lyricHistory));
      await p.setString('lyric_draft',jsonEncode({'topic':lyricTopic.text,'style':lyricStyle,'custom':lyricCustom.text,'duration':lyricDuration,'lyrics':lyricOutput.text,'emotion':lyricEmotion,'title':lyricTitle,'record_id':lyricRecordId}));
    }
  }
  Map<String,dynamic> draft()=>{'name':songName.text,'author':author.text,'prompt':prompt.text,'lyrics':lyrics.text,'ai_lyrics_selected':aiLyricsSelected,
    'custom':custom.text,'style':style,'duration':duration,'voice':voice,'instrumental':instrumental,'group_id':creationGroup,'template_mode':templateMode,'template_id':templateMode?templateId:null,'template_name':templateMode?selectedTemplateStyle:null,'theme_topic':themeTopic.text,'composed_topic':composedTopic,'composed_id':composedId,'chinese_description':chineseDescription};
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
    inlineLyricNote='';
    aiLyricsSelected=!instrumental&&d['ai_lyrics_selected']==true;
    creationGroup=d['group_id']?.toString();
    templateMode=d['template_mode']==true;
    templateId=d['template_id']?.toString();
    themeTopic.text=d['theme_topic']?.toString()??'';
    composedTopic=d['composed_topic']?.toString()??'';composedId=d['composed_id']?.toString()??'';
    chineseDescription=d['chinese_description']?.toString()??'';
  }
  Future<void> newDraft() async {
    if(busy || pending!=null) return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('开始新的创作？'),content:const Text('将清空当前草稿，不影响已保存的作品。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('新建'))]));
    if(yes==true && mounted && !busy) { setState(()=>applyDraft({'author':author.text,'template_mode':templateMode,'template_id':templateId})); await saveDraft(); }
  }
  Future<void> editLyrics() async {
    if(busy) return;
    final c=TextEditingController(text:lyrics.text);
    final value=await Navigator.push<String>(context,MaterialPageRoute(builder:(ctx)=>Scaffold(
      appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,leading:IconButton(tooltip:'返回',onPressed:()=>Navigator.pop(ctx),icon:Icon(Icons.arrow_back_ios_new,color:accent,size:19)),title:Text('编辑歌词',style:TextStyle(color:heading,fontSize:18,fontWeight:FontWeight.w600)),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,c.text),child:const Text('完成'))]),
      body:SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:Column(children:[
        Expanded(child:TextField(controller:c,maxLines:null,expands:true,textAlignVertical:TextAlignVertical.top,style:TextStyle(color:heading,fontSize:16,height:1.85),decoration:editorDecoration('写下你的歌词……'))),
        TextButton.icon(onPressed:c.clear,icon:const Icon(Icons.delete_outline,size:17),label:const Text('清空歌词'),style:TextButton.styleFrom(foregroundColor:muted))
      ]))))));
    if(mounted && value!=null) { setState((){if(value!=lyrics.text){aiLyricsSelected=false;inlineLyricNote='';}lyrics.text=value;}); await saveDraft(); }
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
        try{final modes=jsonDecode(p.getString('mode_drafts')??'{}') as Map;freeDraft=modes['free'] is Map?Map<String,dynamic>.from(modes['free']):null;templateDraft=modes['template'] is Map?Map<String,dynamic>.from(modes['template']):null;}catch(_){}
        try{lyricHistory=(jsonDecode(p.getString('lyric_history')??'[]') as List).map((e)=>Map<String,dynamic>.from(e as Map)).toList();}catch(_){}
        if(author.text.isEmpty)author.text=p.getString('author')??'';
        idea.text=p.getString('idea_draft')??'';
        try{final raw=p.getString('lyric_draft');if(raw!=null){final d=jsonDecode(raw) as Map;lyricTopic.text=d['topic']?.toString()??'';lyricCustom.text=d['custom']?.toString()??'';lyricOutput.text=d['lyrics']?.toString()??'';lyricTitle=d['title']?.toString()??'';lyricRecordId=d['record_id']?.toString()??'';final st=d['style'];if(st is String)lyricStyle=st;lyricEmotion=d['emotion']?.toString()??'自动';final du=d['duration'];if([15,30,60,120,180,300].contains(du))lyricDuration=du as int;}}catch(_){}
        completionId=p.getString('unseen_completion');lyricCompletionId=p.getString('unseen_lyric_completion');
        try{final f=p.getString('last_failure');if(f!=null)lastFailure=Map<String,dynamic>.from(jsonDecode(f) as Map);}catch(_){}
        ready=true;
      });
      try{
        final mode=p.getString('play_mode')??'顺序播放';
        if(['顺序播放','列表循环','随机播放','单曲循环'].contains(mode))await setPlayMode(mode);
        final old=works.where((w)=>w['file']==p.getString('last_playing')).firstOrNull;
        if(old!=null && mounted)await loadQueue(old,position:Duration(milliseconds:p.getInt('last_position')??0));
      }catch(_){}
      if(job!=null && job['kind']!='lyrics'){await saveMusicJobs();await p.remove('pending_task');}
      if(pending!=null){final restored=pending!;upsertLyricAttempt(restored);await persistLyricHistory();if(isTerminal(restored))await clearPending();}
      if(mounted){
        unawaited(refreshTemplates());
        final handoff=pending?['quick_music'];
        final deferredId=handoff is Map?handoff['id']:null;
        for(final j in musicJobs.where((j)=>!isTerminal(j)&&j['id']!=deferredId).toList()){unawaited(monitorMusic(j));}
        if(pending!=null)unawaited(resumePending());
        WidgetsBinding.instance.addPostFrameCallback((_){unawaited(presentCompletion());unawaited(presentLyricCompletion());});
      }
    } catch (e) { if (mounted) { setState(() => ready = true); notify(friendlyCreationError(e,fallback:'暂时无法读取设置，请重试。')); } }
  }
  @override void didChangeAppLifecycleState(AppLifecycleState state){
    if(state==AppLifecycleState.resumed){unawaited(presentCompletion());unawaited(presentLyricCompletion());if(showingSettings)unawaited(refreshConnection());}
    if(state==AppLifecycleState.paused||state==AppLifecycleState.inactive){draftTimer?.cancel();unawaited(saveDraft());}
  }
  void openSettings(){
    FocusManager.instance.primaryFocus?.unfocus();
    if(!mounted)return;
    setState(()=>showingSettings=true);
    unawaited(refreshConnection());
    connectionTimer?.cancel();connectionTimer=Timer.periodic(const Duration(seconds:20),(_){if(mounted&&showingSettings&&appForeground&&(lastCheckedSignature==null||lastCheckedSignature==connectionSignature))unawaited(refreshConnection());});
  }
  void closeSettings(){FocusManager.instance.primaryFocus?.unfocus();connectionTimer?.cancel();if(mounted)setState(()=>showingSettings=false);}
  void closeCustomCreation(){FocusManager.instance.primaryFocus?.unfocus();if(mounted){setState(()=>customCreation=false);unawaited(saveDraft());}}
  void presentPendingResults(){if(!mounted||ModalRoute.of(context)?.isCurrent!=true)return;if(completionId!=null){unawaited(presentCompletion());}else{unawaited(presentLyricCompletion());}}
  void connectionEdited(String _){if(mounted)setState((){connectionState='unknown';connectedRoute='';connection='连接地址已修改，请重新连接';});}
  void notify(String text) {
    if(mounted){final messenger=ScaffoldMessenger.of(context);messenger.hideCurrentSnackBar();messenger.showSnackBar(SnackBar(content:Text(text),duration:const Duration(seconds:3)));}
  }
  void notifyCreationBusy(){
    if(!mounted)return;
    final messenger=ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content:Text(inlineDraftWriting?'正在为你写词，写好后即可继续创作。':'还有一项创作正在进行，请完成或取消后再开始。'),duration:const Duration(seconds:4),action:currentJob==null?null:SnackBarAction(label:'查看进度',onPressed:()=>unawaited(showTask()))));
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
    if(isLegacyWindowsJob(job))throw const FormatException('旧 Windows 服务器任务未迁移，请移除创作记录后重新创作');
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
    if(!connectionConfigured){setState((){connectionState='unknown';connection='尚未设置创作服务';connectedRoute='';});return;}
    final signature=connectionSignature;
    setState((){probing=true;checking=save;connectionState='checking';connection='正在检测连接…';});
    AceApi? a;
    String route='';
    try{
      final local=address.text.trim(),remote=remoteAddress.text.trim();
      if(local.isNotEmpty){final u=Uri.parse(local);if(u.scheme!='http'||!isPrivateHost(u.host)||u.userInfo.isNotEmpty||u.hasQuery||u.hasFragment||(u.path.isNotEmpty&&u.path!='/'))throw const FormatException('内网地址格式不正确，请填写电脑端的局域网地址');}
      if(remote.isNotEmpty&&Uri.parse(remote).scheme!='https')throw const FormatException('外网地址请使用 https:// 开头的安全连接');
      a=api(onRoute:(v)=>route=v);
      final info=await a.engineHealth();
      if(info['gateway']!=true||info['status']!='ok')throw const FormatException('未找到可用的 MUSE 创作服务');
      if(!mounted||signature!=connectionSignature)return;
      if(save){await saveConnection();unawaited(refreshTemplates());}
      if(!mounted||signature!=connectionSignature)return;
      setState((){
        lastCheckedSignature=signature;connectionState='connected';
        connectedRoute=route=='lan'?'内网 HTTPS':route=='public'?'外网 HTTPS':remote.isNotEmpty?'HTTPS':'内网 HTTP';
        connection=save?'连接成功，设置已保存':'创作服务已连接';
      });
    }catch(e){
      if(mounted&&signature==connectionSignature)setState((){lastCheckedSignature=signature;connectionState='error';connectedRoute='';connection=friendlyCreationError(e,fallback:'连接失败，请检查地址和密钥。');});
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
    if(j['phase']=='cancelling'&&['running','queued','submitting'].contains(phase))return;
    if(phase!=null)j['phase']=phase;
    j['message']=message;
    if(j['kind']=='lyrics')status=message;
    if(mounted)setState((){});
  }
  String historyId(Map<String,dynamic> item)=>(item['id']??item['created']??'').toString();
  String historyPhase(Map<String,dynamic> item){
    if(pending!=null&&pending!['id']==historyId(item))return (pending!['phase']??'running').toString();
    return (item['phase']??'succeeded').toString();
  }
  bool historyTerminal(Map<String,dynamic> item)=>['succeeded','failed','cancelled','discarded'].contains(historyPhase(item));
  String historyStatus(Map<String,dynamic> item)=>switch(historyPhase(item)){
    'succeeded'=>'已完成','failed'=>'创作失败','cancelled'=>'已取消','discarded'=>'已清除任务','cancelling'=>'正在取消','retry'=>'等待恢复','queued'=>'排队中','submitting'=>'正在提交',_=>'创作中'
  };
  void upsertLyricAttempt(Map<String,dynamic> job){
    if(job['kind']!='lyrics')return;
    final id=job['id'].toString();
    final payload=Map<String,dynamic>.from(job['payload'] as Map? ?? {});
    final quick=job['quick_music'];
    final source=quick is Map?'音乐创作':job['draft_lyrics']==true?'自定义创作':'AI 写歌词';
    final existing=lyricHistory.where((v)=>historyId(v)==id).firstOrNull;
    final record=existing??<String,dynamic>{
      'id':id,'title':shortText((job['description']??payload['prompt']??'未命名').toString(),24),
      'topic':(job['description']??payload['prompt']??'').toString(),
      'style':job['lyric_style']??'自动','custom':job['lyric_custom']??'',
      'emotion':job['lyric_emotion']??'自动','duration':payload['duration'],
      'lyrics':'','created':job['created']??DateTime.now().toIso8601String(),
      'source':source,'payload':payload,if(job['retry_of']!=null)'retry_of':job['retry_of']
    };
    record['phase']=job['phase']??'submitting';
    record['message']=job['message']??'';
    if(job['history_lyrics'] is String)record['lyrics']=job['history_lyrics'];
    if(isTerminal(job))record['finished']=DateTime.now().toIso8601String();
    if(existing==null)lyricHistory.insert(0,record);
  }
  Future<void> persistLyricHistory()async{
    final p=prefs??await SharedPreferences.getInstance();
    if(!await p.setString('lyric_history',jsonEncode(lyricHistory)))throw Exception('无法保存歌词历史');
  }
  Future<void> finishJob(Map<String,dynamic> j,String phase,String message)async{
    if(isTerminal(j))return;
    updateJob(j,message,phase:phase);
    if(j['kind']=='lyrics'){upsertLyricAttempt(j);await persistLyricHistory();if(pending?['id']==j['id'])await clearPending();}
    else{await saveMusicJobs();}
    if(phase=='succeeded'&&mounted){lastFailure=null;await prefs?.remove('last_failure');}
    if(phase=='cancelled'&&mounted&&!taskViewOpen)notify('已取消创作');
    if(j['inline_draft']==true&&mounted){
      if(phase=='failed'||phase=='cancelled'||phase=='discarded'){
        final note=phase=='failed'?friendlyCreationError(message,fallback:'这次歌词没有写好，请再试一次。'):phase=='cancelled'?'已取消写词':'已移除写词记录';
        setState(()=>inlineLyricNote=note);
        if(phase=='failed'&&(tab!=0||!customCreation||showingSettings))notify(note);
        return;
      }
    }
    if(phase=='failed'&&mounted){lastFailure=j;await prefs?.setString('last_failure',jsonEncode(j));if(!taskViewOpen&&appForeground){if(ModalRoute.of(context)?.isCurrent==true){unawaited(showTask(j));}else{notify('这次创作未完成，可在创作记录中查看。');}}}
  }
  Future<void> savePending(Map<String,dynamic> job) async{
    if(job['kind']!='lyrics'){
      if(!musicJobs.contains(job))musicJobs.insert(0,job);
      await saveMusicJobs();return;
    }
    final p=prefs??await SharedPreferences.getInstance();
    if(!await p.setString('pending_task',jsonEncode(job)))throw Exception('无法保存任务');
    pending=job;upsertLyricAttempt(job);await persistLyricHistory();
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
  List<String> get lyricStyles=>['自动',...templates.map((t)=>t['id'].toString()),'自定义'];
  String lyricStyleLabel(String id)=>id=='自动'?'自由发挥':displayStyle(templates.where((t)=>t['id']==id).firstOrNull?['name']?.toString()??id);
  Future<void> refreshTemplates() async {
    if(!connectionConfigured||loadingTemplates)return;
    final endpoint=serverAddress;
    final cache='prompt_templates_v1_'+endpoint;
    if(mounted)setState(()=>loadingTemplates=true);
    AceApi? a;
    try{
      final cached=prefs?.getString(cache);
      if(cached!=null&&mounted&&serverAddress==endpoint){
        try{final rows=templateRows(Map<String,dynamic>.from(jsonDecode(cached) as Map));setState((){templates=rows;templateStatus='正在使用上次的模板';templateId??=rows.firstOrNull?['id']?.toString();});}catch(_){}
      }else if(mounted){setState(()=>templates=[]);}
      a=api();
      final data=await a.promptTemplates();
      final rows=templateRows(data);
      if(!mounted||serverAddress!=endpoint)return;
      await prefs?.setString(cache,jsonEncode(data));
      if(!mounted||serverAddress!=endpoint)return;
      setState((){templates=rows;templateStatus='';if(!rows.any((t)=>t['id']==templateId))templateId=rows.firstOrNull?['id']?.toString();});
    }catch(e){if(mounted&&serverAddress==endpoint)setState(()=>templateStatus=templates.isEmpty?'模板暂不可用，点击刷新':'正在使用上次的模板');}
    finally{a?.close();if(mounted)setState(()=>loadingTemplates=false);}
  }
  Future<Map<String,dynamic>> composeFor(PromptTemplate t,String topic)async{
    AceApi? a;
    try{a=api();return await a.compose(style:t['id'].toString(),topic:topic);}
    catch(e){if(e is AceRequestError&&[401,403,422].contains(e.code))rethrow;
      if(mounted)setState(()=>templateStatus='正在使用上次的模板');
      return composeCached(t,topic);}
    finally{a?.close();}
  }
  void switchCreationMode(bool value){
    if(value==templateMode||taskActive)return;
    final old=draft();
    if(templateMode)templateDraft=old;else freeDraft=old;
    setState((){
      final next=value?templateDraft:freeDraft;
      applyDraft(next??{'author':author.text,'duration':180,'template_mode':value,'template_id':templateId});
      templateMode=value;
      if(value)templateId??=templates.firstOrNull?['id']?.toString();
    });
    scheduleDraft();
  }
  (IconData,Color,Color) templateArt(PromptTemplate item){
    final n=templateName(item);
    if(n.contains('抒情'))return (Icons.favorite_border,const Color(0xfff3e4ed),const Color(0xffa35d82));
    if(n.contains('民谣'))return (Icons.music_note_outlined,const Color(0xffe2ebe5),const Color(0xff527763));
    if(n.contains('电子'))return (Icons.graphic_eq,const Color(0xffe7ddf6),const Color(0xff7955ba));
    if(n.contains('说唱'))return (Icons.mic_none,const Color(0xfff3eadc),const Color(0xff957044));
    if(n.contains('摇滚'))return (Icons.bolt_outlined,const Color(0xfff3dfdf),const Color(0xffa66565));
    if(n.contains('古风'))return (Icons.air,const Color(0xffe1e9ed),const Color(0xff587d91));
    return (Icons.nights_stay_outlined,const Color(0xffe6e0f2),const Color(0xff77619c));
  }
  Widget templateIcon(PromptTemplate item){
    final art=templateArt(item);
    return Container(width:44,height:44,alignment:Alignment.center,decoration:BoxDecoration(color:art.$2,borderRadius:BorderRadius.circular(12)),child:Icon(art.$1,color:art.$3,size:22));
  }
  Future<void> selectTemplate()async{
    if(taskActive)return;
    if(templates.isEmpty)await refreshTemplates();
    if(!mounted||templates.isEmpty)return;
    final value=await Navigator.push<String>(context,MaterialPageRoute(builder:(c)=>Scaffold(backgroundColor:pageBg,
      appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,leading:IconButton(onPressed:()=>Navigator.pop(c),icon:Icon(Icons.arrow_back_ios_new,color:accent,size:19)),title:Text('选择创作模板',style:TextStyle(color:heading,fontSize:18,fontWeight:FontWeight.w500)),actions:[IconButton(onPressed:()=>Navigator.pop(c),icon:Icon(Icons.close,color:muted,size:20))]),
      body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(20,10,20,20),children:[
        for(final item in templates)Padding(padding:const EdgeInsets.only(bottom:9),child:Material(color:Colors.white,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(17),side:BorderSide(color:item['id']==templateId?accent:Colors.transparent,width:1)),child:InkWell(borderRadius:BorderRadius.circular(17),onTap:()=>Navigator.pop(c,item['id'].toString()),child:Padding(padding:const EdgeInsets.all(12),child:Row(children:[
          templateIcon(item),const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Text(templateName(item),style:TextStyle(color:heading,fontSize:16,fontWeight:FontWeight.w500)),const SizedBox(height:5),Text(item['scene'].toString(),maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(color:subtle,fontSize:12))])),const SizedBox(width:8),Icon(item['id']==templateId?Icons.check_circle:Icons.chevron_right,color:item['id']==templateId?accent:subtle,size:20)
        ])))))
      ])))));
    if(value!=null&&mounted){setState((){templateId=value;composedId='';chineseDescription='';});scheduleDraft();}
  }
  Future<bool> prepareComposition()async{
    final t=selectedTemplate;
    if(t==null){notify('请先选择创作模板');return false;}
    final topic=themeTopic.text.trim();
    if(topic.isEmpty){notify('请输入创作主题');return false;}
    if(taskActive)return false;
    setState(()=>preparingTemplate=true);
    try{
      final result=await composeFor(t,topic);
      if(!mounted)return false;
      setState((){prompt.text=result['caption'].toString();composedTopic=topic;composedId=t['id'].toString();chineseDescription=templateDescription(t,topic,result);});
      await saveDraft();return true;
    }catch(e){notify(friendlyCreationError(e,fallback:'暂时无法完善描述，请再试一次。'));return false;}
    finally{if(mounted)setState(()=>preparingTemplate=false);}
  }
  Future<void> draftLyricAction({bool composeFirst=false})async{
    if(taskActive){notifyCreationBusy();return;}
    if(!ready){notify('正在准备创作，请稍后再试。');return;}
    if(instrumental)return;
    if(templateMode&&composeFirst){if(!await prepareComposition())return;}
    if(templateMode&&selectedTemplate==null){notify('请先选择创作模板');return;}
    if(!mounted||taskActive||instrumental)return;
    final t=templateMode?selectedTemplate:null;
    final topic=templateMode?themeTopic.text.trim():prompt.text.trim();
    if(topic.isEmpty){notify('请先输入创作主题或音乐描述');return;}
    if(lyrics.text.trim().isNotEmpty){final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('重新创作歌词？'),content:const Text('新歌词写好后才会换下原来的歌词。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('继续'))]));if(yes!=true||!mounted||taskActive)return;}
    final st=t==null?resolvedStyle:templateLyricStyle(t,{'lyrics':t['lyrics']});
    await generateLyrics(draftRequest:{'prompt':shortText(topic,500),'style':shortText(st,500),'duration':duration,'voice':voice});
  }
  void toggleAiLyrics(){
    if(taskActive){notifyCreationBusy();return;}
    if(instrumental)return;
    unawaited(HapticFeedback.selectionClick());
    unawaited(draftLyricAction());
  }
  Future<void> startCustom()async{
    if(taskActive){notifyCreationBusy();return;}
    if(!ready)return;
    if(!templateMode&&selectedStyles.contains('自定义')&&custom.text.trim().isEmpty){notify('请输入自定义风格');return;}
    if(templateMode&&(composedTopic!=themeTopic.text.trim()||composedId!=templateId||prompt.text.trim().isEmpty)){if(!await prepareComposition())return;}
    if(!instrumental&&(aiLyricsSelected||lyrics.text.trim().isEmpty)){
      final t=templateMode?selectedTemplate:null;
      final topic=(templateMode?themeTopic.text:prompt.text).trim();
      if(topic.isEmpty){notify('请输入创作主题');return;}
      final id=newRequestId();final snapshot=draft()..['resolved_style']=(templateMode?'':resolvedStyle)..['ai_lyrics_selected']=false;
      await generateLyrics(quick:{'id':id,'submitted':false,'server':serverAddress,'lan_host':localTlsHost,'server_generation':museServerGeneration,'kind':'music','created':DateTime.now().toIso8601String(),'description':topic,'name':songName.text.trim().isEmpty?shortText(topic,20):songName.text.trim(),'author':author.text.trim(),'draft':snapshot,'group_id':creationGroup??id,'lyric_style':t==null?resolvedStyle:templateLyricStyle(t,{'lyrics':t['lyrics']})});return;
    }
    await generate();
  }
  Future<void> deleteLyricHistory(Map<String,dynamic> item)async{
    if(!historyTerminal(item))return;
    final id=historyId(item);
    setState((){
      lyricHistory.removeWhere((v)=>historyId(v)==id);
      if(lyricRecordId==id){lyricRecordId='';lyricOutput.clear();lyricTitle='';}
      if(lyricCompletionId==id)lyricCompletionId=null;
      if(lastFailure?['id']==id)lastFailure=null;
    });
    if(prefs?.getString('unseen_lyric_completion')==id)await prefs?.remove('unseen_lyric_completion');
    if(lastFailure==null)await prefs?.remove('last_failure');
    await persistLyricHistory();await saveDraft();
  }
  Future<void> showLyricHistory()async{
    final choice=await Navigator.push<(Map<String,dynamic>,bool)>(context,MaterialPageRoute(builder:(c)=>Scaffold(
      backgroundColor:pageBg,appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,title:Text('歌词历史',style:TextStyle(color:heading,fontSize:18,fontWeight:FontWeight.w500)),leading:IconButton(onPressed:()=>Navigator.pop(c),icon:Icon(Icons.arrow_back_ios_new,color:accent,size:19))),
      body:SafeArea(child:StatefulBuilder(builder:(c,refresh)=>StreamBuilder<int>(stream:Stream.periodic(const Duration(seconds:1),(i)=>i),builder:(c,tick){
        return ListView(padding:const EdgeInsets.fromLTRB(20,10,20,24),children:[
          if(lyricHistory.isEmpty)Padding(padding:const EdgeInsets.all(24),child:Column(children:[Icon(Icons.history,color:subtle,size:36),const SizedBox(height:12),Text('还没有创作记录',textAlign:TextAlign.center,style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500)),const SizedBox(height:6),Text('每一次灵感，都会在这里留下痕迹。',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:13))])),
          for(final item in lyricHistory)Padding(padding:const EdgeInsets.only(bottom:10),child:customCard(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Row(children:[
              Expanded(child:Text((item['title']??item['topic']??'未命名').toString(),maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(color:heading,fontSize:16,fontWeight:FontWeight.w500))),
              Container(padding:const EdgeInsets.symmetric(horizontal:9,vertical:5),decoration:BoxDecoration(color:historyPhase(item)=='failed'?const Color(0xfff8e9ec):tint,borderRadius:BorderRadius.circular(10)),child:Text(historyStatus(item),style:TextStyle(color:historyPhase(item)=='failed'?const Color(0xffa14e65):muted,fontSize:11,fontWeight:FontWeight.w500))),
            ]),
            const SizedBox(height:5),
            Text(((item['created']??'').toString().replaceFirst('T',' ').split('.').first)+' · '+(item['source']??'AI 写歌词').toString()+(item['retry_of']!=null?' · 再次创作':''),style:TextStyle(color:subtle,fontSize:11)),
            const SizedBox(height:6),
            if(historyPhase(item)=='succeeded'||historyPhase(item)=='failed')Text(historyPhase(item)=='succeeded'?(isNumberedPinyin((item['lyrics']??'').toString())?'这首旧歌词没有保存中文原文':lyricsForReading((item['lyrics']??'').toString())):friendlyCreationError(item['message']??''),maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(color:muted,fontSize:13)),
            const SizedBox(height:6),
            Row(children:[
              if(historyTerminal(item))...[
                TextButton(onPressed:()=>Navigator.pop(c,(item,false)),child:Text(historyPhase(item)=='succeeded'&&(item['lyrics']??'').toString().trim().isNotEmpty?'查看歌词':'查看创作内容')),
                TextButton(onPressed:()=>Navigator.pop(c,(item,true)),child:const Text('再次创作')),
                const Spacer(),
                IconButton(tooltip:'删除记录',icon:const Icon(Icons.delete_outline,color:Color(0xffb65e72),size:19),onPressed:()async{
                  final yes=await showDialog<bool>(context:c,builder:(d)=>AlertDialog(title:const Text('删除歌词记录？'),content:const Text('仅删除此条歌词历史，不影响已生成的音乐作品。'),actions:[TextButton(onPressed:()=>Navigator.pop(d,false),child:const Text('取消')),FilledButton(style:FilledButton.styleFrom(backgroundColor:const Color(0xffb65e72)),onPressed:()=>Navigator.pop(d,true),child:const Text('删除'))]));
                  if(yes==true&&mounted){await deleteLyricHistory(item);if(c.mounted)refresh((){});}
                })
              ]else TextButton(onPressed:(){if(currentJob!=null){Navigator.pop(c);unawaited(showTask());}},child:const Text('查看进度'))
            ])
          ])))
        ]);
      })))
    )));
    if(!mounted||choice==null)return;
    final item=choice.$1,retry=choice.$2;
    if(taskActive){
      if(!retry&&historyPhase(item)=='succeeded'){
        await showDialog<void>(context:context,builder:(c)=>AlertDialog(title:Text((item['title']??'歌词作品').toString()),content:SingleChildScrollView(child:SelectableText(lyricsForReading((item['lyrics']??'').toString()))),actions:[TextButton(onPressed:()=>Navigator.pop(c),child:const Text('关闭'))]));
      }else{notifyCreationBusy();}
      return;
    }
    setState((){
      lyricTopic.text=(item['topic']??'').toString();lyricOutput.text=(item['lyrics']??'').toString();
      lyricTitle=(item['title']??'').toString();lyricRecordId=historyId(item);
      lyricStyle=(item['style']??'自动').toString();lyricEmotion=(item['emotion']??'自动').toString();
      lyricCustom.text=(item['custom']??'').toString();
      lyricDuration=[15,30,60,120,180,300].contains(item['duration'])?item['duration'] as int:60;
      tab=2;customCreation=false;
    });
    await saveDraft();if(!mounted)return;
    if(retry){await generateLyrics(historyRetry:item);}
    else if(historyPhase(item)=='succeeded'&&lyricOutput.text.trim().isNotEmpty){await showLyricResult();}
    else{notify(historyStatus(item)+'，已找回上次的创作内容');}
  }

  Future<void> generateIdea() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive){notifyCreationBusy();return;}if(!ready)return;
    final text=idea.text.trim();
    if(text.isEmpty){notify('先写下一点创作灵感');return;}
    final id=newRequestId();
    var caption=text;PromptTemplate? matched;
    if(templates.isNotEmpty){
      matched=matchTemplate(templates,text);
      if(matched!=null){setState(()=>preparingTemplate=true);try{final result=await composeFor(matched,shortText(text,100));caption=result['caption'].toString()+(text.runes.length>100?' Additional theme context: '+text:'');}catch(e){notify(friendlyCreationError(e,fallback:'暂时无法读取模板，请刷新重试。'));return;}finally{if(mounted)setState(()=>preparingTemplate=false);}}
    }
    if(!mounted||taskActive)return;
    final snapshot=<String,dynamic>{'name':'','author':author.text.trim(),'prompt':caption,'lyrics':'',
      'custom':'','style':'自动','duration':60,'voice':'自动','instrumental':false,'group_id':id,'template_mode':matched!=null,'template_id':matched?['id'],'template_name':matched?['name'],'theme_topic':shortText(text,100),'composed_topic':shortText(text,100),'composed_id':matched?['id']};
    final quick=<String,dynamic>{'id':id,'submitted':false,'server':serverAddress,'lan_host':localTlsHost,
      'server_generation':museServerGeneration,'kind':'music','created':DateTime.now().toIso8601String(),
      'description':text,'name':text.characters.take(20).toString(),'author':author.text.trim(),'draft':snapshot,'group_id':id,'lyric_style':matched==null?'':templateLyricStyle(matched,{'lyrics':matched['lyrics']})};
    await generateLyrics(quick:quick);
  }
  Future<void> generateLyrics({Map<String,dynamic>? quick,Map<String,dynamic>? draftRequest,Map<String,dynamic>? historyRetry}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive){notifyCreationBusy();return;}if(!ready)return;
    if(quick==null&&draftRequest==null&&lyricTopic.text.trim().isEmpty){notify('请输入创作主题');return;}
    if(quick==null&&draftRequest==null&&lyricStyle=='自定义'&&lyricCustom.text.trim().isEmpty){notify('请输入歌词风格');return;}
    if(!connectionConfigured){openSettings();notify('请先连接创作服务');return;}
    if(quick==null&&draftRequest==null&&historyRetry==null&&lyricOutput.text.trim().isNotEmpty){
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('重新生成歌词？'),content:const Text('新歌词写好后会显示新版本，原来的歌词仍在历史中。'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('重新生成'))]));
      if(yes!=true||!mounted||taskActive)return;
    }
    setState((){busy=true;writingLyrics=true;inlineLyricStarting=draftRequest!=null;if(inlineLyricStarting)inlineLyricNote='';status='正在创作歌词…';});
    AceApi? a;
    try{
      a=api();
      final lt=templates.where((t)=>t['id']==lyricStyle).firstOrNull;
      final lyricBase=lt==null?(lyricStyle=='自定义'?lyricCustom.text.trim():lyricStyle=='自动'?'':lyricStyle):templateLyricStyle(lt,{'lyrics':lt['lyrics']});
      final payload=draftRequest??(historyRetry?['payload'] is Map?Map<String,dynamic>.from(historyRetry!['payload'] as Map):null)??<String,dynamic>{'prompt':shortText((quick?['description']??lyricTopic.text.trim()).toString(),500),'style':shortText(quick!=null?(quick['lyric_style']??'').toString():lyricBase+(lyricEmotion=='自动'?'':'；情绪：'+lyricEmotion),500),'duration':quick!=null?(quick['draft'] as Map)['duration']:lyricDuration,'voice':quick!=null?(quick['draft'] as Map)['voice']??'自动':'自动'};
      await saveConnection();
      final job=<String,dynamic>{'id':newRequestId(),'submitted':false,'server':serverAddress,'lan_host':localTlsHost,'server_generation':museServerGeneration,'kind':'lyrics','created':DateTime.now().toIso8601String(),'payload':payload,'description':payload['prompt'],'phase':'submitting','message':'正在准备创作…',if(quick!=null)'quick_music':quick,if(draftRequest!=null)'draft_lyrics':true,if(draftRequest!=null)'inline_draft':true,'lyric_style':lyricStyle,'lyric_emotion':lyricEmotion,'lyric_custom':lyricCustom.text,if(historyRetry!=null)'retry_of':historyId(historyRetry) else if(quick==null&&draftRequest==null&&lyricRecordId.isNotEmpty&&lyricHistory.any((v)=>historyId(v)==lyricRecordId&&v['topic']==lyricTopic.text.trim()))'retry_of':lyricRecordId};
      await savePending(job);
      if(mounted){setState((){});if(job['inline_draft']!=true)unawaited(showTask(job));}
      await submitIntent(a,job);
      if(mounted)await collect(a,job);
    }catch(e){
      if(e is AceRequestError&&[401,403,409,422,429].contains(e.code)&&pending?['submitted']==false){final job=pending;if(job!=null)await finishJob(job,'failed',friendlyCreationError(e,fallback:'这次歌词没有写好，请再试一次。'));}
      if(mounted){setState(()=>status=pending==null?friendlyCreationError(e,fallback:'这次歌词没有写好，请再试一次。'):'创作记录已保留，请重新连接查看进度。');if(pending!=null)updateJob(pending!,status,phase:'retry');}
      if(mounted&&pending==null&&!taskViewOpen){if(draftRequest!=null){setState(()=>inlineLyricNote=status);}else{notify(status);}}
    }finally{a?.close();if(mounted)setState((){busy=false;writingLyrics=false;inlineLyricStarting=false;});}
  }
  Future<void> useLyrics({VoidCallback? onAccepted})async{
    final value=lyricOutput.text.trim();
    if(value.isEmpty)return;
    if(taskActive){notifyCreationBusy();return;}
    if((lyrics.text.trim().isNotEmpty&&lyrics.text.trim()!=value)||(prompt.text.trim().isNotEmpty&&prompt.text.trim()!=lyricTopic.text.trim())){
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('为这首歌词谱曲？'),content:const Text('将带上这首歌词继续谱曲，当前草稿会被替换，已保存的作品不受影响。'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('替换'))]));
      if(yes!=true||!mounted)return;
    }
    if(!mounted||taskActive)return;
    onAccepted?.call();
    FocusManager.instance.primaryFocus?.unfocus();
    if(mounted)setState((){
      previousLyrics=lyrics.text;lyrics.text=value;aiLyricsSelected=false;
      final topic=lyricTopic.text.trim()+(lyricEmotion=='自动'?'':'；情绪：'+lyricEmotion);
      prompt.text=topic;duration=lyricDuration;instrumental=false;creationGroup=null;voice='自动';
      songName.text=lyricTitle.trim();
      final t=templates.where((t)=>t['id']==lyricStyle).firstOrNull;
      templateMode=t!=null;templateId=t?['id']?.toString();themeTopic.text=shortText(topic,100);
      style=lyricStyle=='自定义'?'自定义':'自动';custom.text=lyricStyle=='自定义'?lyricCustom.text:'';
      composedId='';composedTopic='';customCreation=true;tab=0;showingSettings=false;
    });
    await saveDraft();
  }
  Future<void> generate() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if(taskActive){notifyCreationBusy();return;}if(!ready)return;
    if (prompt.text.trim().isEmpty) { notify('请输入音乐描述'); return; }
    if (!instrumental && lyrics.text.trim().isEmpty) { notify('请输入或粘贴歌词，纯音乐请开启纯音乐开关'); return; }
    if (!connectionConfigured) { openSettings(); notify('请先连接创作服务'); return; }
    if (!templateMode && selectedStyles.contains('自定义') && custom.text.trim().isEmpty) { notify('请输入自定义风格'); return; }
    setState(()=>submittingMusic=true);
    try {
      final description=templateMode?resolveCaptionVoice(prompt.text.trim(),voice,instrumental):prompt.text.trim();
      final payload=AceApi.payload(prompt:description,lyrics:lyrics.text,instrumental:instrumental,duration:duration,
        voice:{'自动':'自动','男声':'male vocals','女声':'female vocals','男女合唱':'male and female duet'}[voice]!,style:templateMode?'':resolvedStyle);
      final job=<String,dynamic>{'id':newRequestId(),'submitted':false,'server':serverAddress,'lan_host':localTlsHost,'server_generation':museServerGeneration,'kind':'music',
        'created':DateTime.now().toIso8601String(),'description':description,'name':songName.text.trim().isEmpty?(templateMode?themeTopic.text.trim():description).characters.take(20).toString():songName.text.trim(),
        'author':author.text.trim(),'payload':payload,'draft':draft(),'group_id':creationGroup??newRequestId(),'phase':'submitting','message':'正在准备创作…'};
      await saveConnection();
      await savePending(job);
      if(!mounted)return;
      setState((){});
      unawaited(monitorMusic(job));
      unawaited(showTask(job));
    }catch(e){notify(friendlyCreationError(e,fallback:'暂时无法保存创作，请再试一次。'));}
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
        if(e is AceRequestError&&[401,403,409,422,429].contains(e.code)&&job['submitted']==false){await finishJob(job,'failed',friendlyCreationError(e));}
        else updateJob(job,'创作记录已保留，请重新连接查看进度。',phase:'retry');
      }
      try{await saveMusicJobs();}catch(_){}
    }finally{a?.close();monitoring.remove(job);if(mounted)setState((){});}
  }
  Future<void> resumePending() async {
    final job = pending;
    if (!mounted || busy || job == null) return;
    setState(() { busy = true; writingLyrics=job['kind']=='lyrics'; status = '正在找回创作进度…'; });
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
      if(e is AceRequestError&&[401,403,409,422,429].contains(e.code)&&job['submitted']==false)await finishJob(job,'failed',friendlyCreationError(e,fallback:'这次歌词没有写好，请再试一次。'));
      if (mounted) {setState(() => status = pending == null ? friendlyCreationError(e) : '创作记录已保留，请重新连接查看进度。');if(pending==job)updateJob(job,status,phase:'retry');}
    } finally { a?.close(); if(mounted) setState(() {busy = false;writingLyrics=false;}); }
  }
  Future<void> clearPending() async {
    final p = prefs ?? await SharedPreferences.getInstance();
    if (!await p.remove('pending_task')) throw Exception('无法移除创作记录');
    pending = null;
  }
  Future<void> collect(AceApi a, Map<String,dynamic> job) async {
    final id = job['id'] as String;
    final description = job['description'] as String;
    final payload = Map<String,dynamic>.from(job['payload'] as Map);
    final isLyrics=job['kind']=='lyrics';
    updateJob(job,isLyrics?'正在准备写歌词…':'正在准备音乐…',phase:'running');
    List<Map<String,dynamic>>? result;
    final deadline = DateTime.now().add(const Duration(minutes: 45));
    int failures = 0;
    while (mounted && !isTerminal(job) && DateTime.now().isBefore(deadline)) {
      try {
        result = await a.query(id);
        if(!mounted||isTerminal(job))return;
        failures = 0;
        if (result != null) break;
        if(mounted)updateJob(job,a.taskState=='cancelling'?'正在取消创作…':a.taskState=='queued'?'排队中 · 前方 ${a.ahead} 个任务':isLyrics?'正在生成歌词…':'正在生成音乐…',phase:a.taskState=='queued'?'queued':a.taskState=='cancelling'?'cancelling':'running');
      } on AceTaskCancelled {
        await finishJob(job,'cancelled','任务已取消');
        return;
      } on AceTaskFailed catch(e) {
        await finishJob(job,'failed',friendlyCreationError(e));
        return;
      } catch(e) {
        failures++;
        if (failures >= 3) rethrow;
        if (mounted) updateJob(job,'连接暂时中断，正在重试…');
      }
      await Future<void>.delayed(Duration(seconds:failures > 0 ? 8 : (isLyrics ? 1 : 3)));
    }
    if (!mounted||isTerminal(job)) return;
    if (result == null) throw Exception('等待时间有点长，请重新连接查看进度');
    if(isLyrics){
      String value;
      try{value=readableLyrics(result.firstOrNull??<String,dynamic>{});}
      on FormatException catch(e){await finishJob(job,'failed',friendlyCreationError(e));return;}
      job['history_lyrics']=value;upsertLyricAttempt(job);await persistLyricHistory();
      if(job['quick_music'] is Map){
        final seed=job['quick_music'] as Map;
        final music=musicJobs.where((j)=>j['id']==seed['id']).firstOrNull??quickMusicJob(job,value);
        await savePending(music);
        await finishJob(job,'succeeded','歌词已生成');
        if(mounted&&!isTerminal(music))unawaited(monitorMusic(music));
        return;
      }
      if(job['draft_lyrics']==true){previousLyrics=lyrics.text;lyrics.text=value;aiLyricsSelected=false;}else{lyricOutput.text=value;lyricTitle=shortText(job['description'].toString(),24);lyricRecordId=job['id'].toString();}
      await saveDraft();
      if(job['inline_draft']==true){
        await finishJob(job,'succeeded','歌词已生成');
        if(mounted){setState(()=>inlineLyricNote='歌词已写好');if(appForeground){unawaited(HapticFeedback.lightImpact());if(tab!=0||!customCreation||showingSettings)notify('歌词已写好，并为你保存。');}}
        return;
      }
      lyricCompletionId=job['id'].toString();await prefs?.setString('unseen_lyric_completion',lyricCompletionId!);
      await finishJob(job,'succeeded','歌词已生成');
      if(mounted&&!taskViewOpen)unawaited(presentLyricCompletion());return;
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
  Future<void> presentLyricCompletion()async{
    if(!mounted||!appForeground||taskViewOpen||presentingLyricCompletion||lyricCompletionId==null||ModalRoute.of(context)?.isCurrent!=true)return;
    final id=lyricCompletionId!;
    final record=lyricHistory.where((v)=>historyId(v)==id).firstOrNull;
    if(record==null||historyPhase(record)!='succeeded')return;
    final isDraft=record['source']=='自定义创作';
    presentingLyricCompletion=true;
    try{
      final view=await showDialog<bool>(context:context,barrierDismissible:false,builder:(c)=>PopScope(canPop:false,child:Dialog(
        backgroundColor:pageBg,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(24)),child:Padding(padding:const EdgeInsets.fromLTRB(22,26,22,16),child:Column(mainAxisSize:MainAxisSize.min,children:[
          Container(width:64,height:64,decoration:BoxDecoration(color:tint,shape:BoxShape.circle),child:Icon(Icons.check_circle_outline,color:accent,size:38)),
          const SizedBox(height:18),Text('歌词创作完成',textAlign:TextAlign.center,style:TextStyle(color:heading,fontSize:23,fontWeight:FontWeight.w600)),
          const SizedBox(height:10),Text((record['title']??'我的歌词').toString(),maxLines:2,overflow:TextOverflow.ellipsis,textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:16)),
          const SizedBox(height:8),Text(isDraft?'歌词已写好，并为你保存。':'心事已写成诗。歌词已为你保存。',textAlign:TextAlign.center,style:TextStyle(color:subtle,fontSize:13)),
          const SizedBox(height:24),musePrimary(isDraft?'返回创作':'查看歌词',Icons.arrow_forward,()=>Navigator.pop(c,true)),
          TextButton(onPressed:()=>Navigator.pop(c,false),child:Text('稍后查看',style:TextStyle(color:muted)))
        ]))
      )));
      if(!mounted)return;
      if(lyricCompletionId==id){lyricCompletionId=null;await prefs?.remove('unseen_lyric_completion');}
      if(view!=true||!mounted)return;
      if(taskActive&&currentJob!=null){notifyCreationBusy();return;}
      Navigator.of(context).popUntil((route)=>route.isFirst);
      if(isDraft){setState((){tab=0;showingSettings=false;customCreation=true;});return;}
      setState((){
        tab=2;showingSettings=false;customCreation=false;
        lyricTopic.text=(record['topic']??'').toString();lyricOutput.text=(record['lyrics']??'').toString();
        lyricTitle=(record['title']??'').toString();lyricRecordId=id;
        lyricStyle=(record['style']??'自动').toString();lyricEmotion=(record['emotion']??'自动').toString();
        lyricCustom.text=(record['custom']??'').toString();
        if([15,30,60,120,180,300].contains(record['duration']))lyricDuration=record['duration'] as int;
      });
      await saveDraft();
      await WidgetsBinding.instance.endOfFrame;
      if(mounted)await showLyricResult();
    }finally{presentingLyricCompletion=false;}
  }
  Future<void> presentCompletion()async{
    if(!mounted||!appForeground||taskViewOpen||presentingLyricCompletion||completionId==null||ModalRoute.of(context)?.isCurrent!=true)return;
    final job=musicJobs.where((j)=>j['id']==completionId&&j['phase']=='succeeded').firstOrNull;
    if(job==null)return;
    await showTask(job);
  }
  Future<void> acknowledgeCompletion(String id)async{
    if(completionId==id){completionId=null;await prefs?.remove('unseen_completion');}
  }
  String creationTitle(Map<String,dynamic> job){
    final seed=job['quick_music'];
    final raw=(job['name']??(seed is Map?seed['name']:null)??job['description']??'音乐创作').toString().trim();
    return raw.isEmpty?'音乐创作':shortText(raw,20);
  }
  String creationSummary(Map<String,dynamic> job){
    final seed=job['quick_music'];
    final d=job['draft']??(seed is Map?seed['draft']:null);
    final p=job['payload'];
    final parts=<String>[];
    if(d is Map){
      final st=(d['template_name']??d['style']??'').toString();
      if(st.isNotEmpty)parts.add(st=='自动'?'自动风格':displayStyle(st));
      parts.add(d['instrumental']==true?'纯音乐':(d['voice']??'自动').toString());
    }else if(p is Map){
      final v=(p['voice']??'').toString();
      if(['自动','男声','女声','男女合唱'].contains(v))parts.add(v);
    }
    final seconds=d is Map?d['duration']:p is Map?p['duration']:null;
    if(seconds is num&&seconds>0)parts.add(seconds%60==0?'${seconds~/60} 分钟':'${seconds.round()} 秒');
    return parts.join(' · ');
  }
  String creationPhaseLabel(Map<String,dynamic> job){
    switch(job['phase']){
      case 'submitting':return '正在准备创作';
      case 'queued':return '排队中';
      case 'saving':return '正在保存作品';
      case 'retry':return '等待重新连接';
      case 'cancelling':return '正在取消';
      case 'failed':return '创作未完成';
      default:return job['kind']=='lyrics'?'正在生成歌词':'正在生成音乐';
    }
  }
  Widget homeCreationStatus(){
    if(currentJob==null&&lastFailure==null&&!taskActive)return const SizedBox.shrink();
    return StreamBuilder<int>(stream:Stream.periodic(const Duration(seconds:1),(v)=>v),builder:(c,s){
      final running=taskActive;
      final job=currentJob??(running?null:lastFailure);
      if(job==null&&!running)return const SizedBox.shrink();
      final started=DateTime.tryParse(job?['created']?.toString()??'');
      final detail=job==null?'正在准备创作':creationPhaseLabel(job);
      return Padding(padding:const EdgeInsets.only(bottom:12),child:customCard(InkWell(borderRadius:BorderRadius.circular(12),
        onTap:job==null?null:()=>showTask(job),child:Padding(padding:const EdgeInsets.symmetric(vertical:5),child:Column(children:[
          Row(children:[
            Container(width:44,height:44,alignment:Alignment.center,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(12)),
              child:Icon(running?Icons.graphic_eq:Icons.info_outline,color:accent,size:24)),
            const SizedBox(width:10),
            Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text(job==null?'音乐创作':creationTitle(job),maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500)),
              const SizedBox(height:4),
              Text(detail+(running&&started!=null?' · '+clock(DateTime.now().difference(started)):''),maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:muted,fontSize:12))
            ])),
            if(job!=null)...[Text('查看',style:TextStyle(color:accent,fontSize:13)),const SizedBox(width:3),Icon(Icons.chevron_right,color:accent,size:18)]
          ]),
          if(running&&job?['phase']!='retry')...[const SizedBox(height:9),ClipRRect(borderRadius:BorderRadius.circular(4),
            child:LinearProgressIndicator(minHeight:3,color:accent.withValues(alpha:.7),backgroundColor:tint,semanticsLabel:'创作状态动画'))]
        ]))),polish:false));
    });
  }
  final _audioSamples=<String,Future<List<double>>>{};
  Future<List<double>> realSamples(Map<String,dynamic> w)=>_audioSamples.putIfAbsent(w['file'].toString(),()async{
    try{final info=await MuseMedia.info(await localFile(w));return (info['samples'] as List).map((v)=>(v as num).toDouble()).toList();}
    catch(_){return <double>[];}
  });
  Widget resultWave(Map<String,dynamic> w)=>FutureBuilder<List<double>>(future:realSamples(w),builder:(c,s){
    if(s.data==null||s.data!.isEmpty)return const SizedBox.shrink();
    return Padding(padding:const EdgeInsets.symmetric(vertical:12),child:SizedBox(height:35,width:double.infinity,child:CustomPaint(key:const ValueKey('completed-audio-waveform'),painter:_ResultWaveArt(s.data!))));
  });
  Widget musePrimary(String label,IconData icon,VoidCallback? tap)=>SizedBox(width:double.infinity,height:54,child:FilledButton.icon(
    style:FilledButton.styleFrom(backgroundColor:accent,foregroundColor:Colors.white,disabledBackgroundColor:const Color(0xffe6deef),disabledForegroundColor:const Color(0xff9585ad),elevation:0,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))),
    onPressed:tap,icon:Icon(icon,size:19),label:Text(label,style:const TextStyle(fontSize:16,fontWeight:FontWeight.w500))));
  Widget museActionCard(String label,IconData icon,VoidCallback? tap,{String? subtitle})=>Material(
    color:Colors.white,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16),side:const BorderSide(color:Color(0xffeee9f4),width:.65)),clipBehavior:Clip.antiAlias,child:InkWell(onTap:tap,borderRadius:BorderRadius.circular(16),
      child:Padding(padding:const EdgeInsets.symmetric(horizontal:5,vertical:14),child:Column(mainAxisSize:MainAxisSize.min,children:[
        Icon(icon,color:tap==null?subtle:accent,size:23),const SizedBox(height:8),
        Text(label,textAlign:TextAlign.center,style:TextStyle(color:tap==null?subtle:heading,fontSize:15,fontWeight:FontWeight.w400)),
        if(subtitle!=null)...[const SizedBox(height:8),Text(subtitle,textAlign:TextAlign.center,style:TextStyle(color:subtle,fontSize:12,height:1.4))]
      ]))));
  Widget savedNote(String label)=>Row(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(Icons.check_circle_outline,color:subtle,size:14),const SizedBox(width:7),Flexible(child:Text(label,style:TextStyle(color:subtle,fontSize:12)))]);
  Future<void> showTask([Map<String,dynamic>? selected]) async {
    final original=selected??currentJob;
    if(taskViewOpen||!mounted||original==null||!appForeground)return;
    final started=DateTime.tryParse(original['created']?.toString()??'')??DateTime.now();
    String? displayedId;
    Map<String,dynamic>? audition,exportWork;
    bool continueMusic=false,viewLyrics=false,editFailure=false,retryFailure=false,shareVideo=false,editResult=false;
    Map<String,dynamic>? failedJob;
    bool terminalExitScheduled=false;
    taskViewOpen=true;
    try{
      await Navigator.of(context).push<void>(MaterialPageRoute(builder:(ctx)=>Scaffold(backgroundColor:pageBg,body:SafeArea(
        child:StreamBuilder<int>(stream:Stream.periodic(const Duration(milliseconds:350),(v)=>v),builder:(c,s){
          final seed=original['quick_music'];
          final next=seed is Map&&pending!=original?musicJobs.where((j)=>j['id']==seed['id']).firstOrNull:null;
          final job=next??original;
          final lyricJob=job['kind']=='lyrics';
          final musicFlow=!lyricJob||seed is Map;
          final active=lyricJob?pending==job&&!isTerminal(job):!isTerminal(job);
          final success=job['phase']=='succeeded';
          final result=success&&!lyricJob?resultWork(job):null;
          if(!terminalExitScheduled&&(job['phase']=='cancelled'||(success&&lyricJob&&seed is! Map))){
            terminalExitScheduled=true;
            WidgetsBinding.instance.addPostFrameCallback((_){
              if(!ctx.mounted||ModalRoute.of(ctx)?.isCurrent!=true){terminalExitScheduled=false;return;}
              if(job['phase']=='cancelled'){notify('已取消创作');}
              Navigator.pop(ctx);
            });
          }
          if(result!=null)displayedId=job['id'].toString();
          final retry=active&&(lyricJob?!busy:job['phase']=='retry'&&!monitoring.contains(job));
          final cancelBusy=lyricJob?cancelling:cancellingMusic.contains(job);
          final message=lyricJob?(job['message']??status).toString():(job['message']??'正在准备创作…').toString();
          return SingleChildScrollView(child:Padding(padding:const EdgeInsets.fromLTRB(20,4,20,20),child:AnimatedSwitcher(duration:const Duration(milliseconds:320),child:Column(
            key:ValueKey(active?'active':success?'success':'end'),mainAxisSize:MainAxisSize.min,children:[
            Row(children:[
              SizedBox(width:44,child:IconButton(tooltip:'收起',onPressed:()=>Navigator.pop(ctx),icon:Icon(Icons.keyboard_arrow_down,color:muted,size:23))),
              Expanded(child:Text(result!=null?'创作完成':musicFlow?'音乐创作':'歌词创作',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:17,fontWeight:FontWeight.w400))),
              SizedBox(width:44,child:IconButton(tooltip:active?'最小化':'关闭',onPressed:()=>Navigator.pop(ctx),icon:Icon(active?Icons.remove:result!=null?Icons.check:Icons.close,color:accent,size:20)))
            ]),
            if(result!=null)...[
              const SizedBox(height:16),
              Text('属于你的音乐，诞生了。',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:16)),
              const SizedBox(height:24),
              LayoutBuilder(builder:(c,box)=>GestureDetector(onTap:()=>changeCover(result),child:Container(
                width:math.min(box.maxWidth*.88,320.0),height:math.min(box.maxWidth*.88,320.0),
                decoration:BoxDecoration(borderRadius:BorderRadius.circular(16),boxShadow:[BoxShadow(color:heading.withValues(alpha:.12),blurRadius:15,offset:const Offset(0,7))]),
                child:workCover(result)))),
              const SizedBox(height:18),
            ]else...[
              const SizedBox(height:10),
              SizedBox(width:270,height:220,child:active?const _CreationPulse():job['phase']=='failed'?const CustomPaint(painter:_BrokenRecordArt()):Icon(success?Icons.check_circle_rounded:Icons.info_outline,color:accent,size:68)),
              const SizedBox(height:14),
              Text(active?(musicFlow?'正在创作你的音乐':'正在写歌词'):success?'歌词生成完成':job['phase']=='failed'?'灵感，偶尔也会走神。':'创作已结束',textAlign:TextAlign.center,style:TextStyle(fontSize:23,height:1.25,fontWeight:FontWeight.w600,color:heading)),
              const SizedBox(height:12),
            ],
            if(active)...[
              Text(waitingLine((seed is Map?seed['id']??original['id']:original['id']).toString()),textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:14)),const SizedBox(height:18),
              Text(clock(DateTime.now().difference(started)),style:TextStyle(fontSize:29,fontWeight:FontWeight.w600,fontFeatures:const [ui.FontFeature.tabularFigures()],color:accent)),
              const SizedBox(height:3),Text('已用时间',style:TextStyle(color:subtle,fontSize:12)),
              const SizedBox(height:20),
              customCard(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Padding(padding:const EdgeInsets.only(top:7),child:Text(creationTitle(job),maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:18,fontWeight:FontWeight.w500,color:heading))),
                if(creationSummary(job).isNotEmpty)...[const SizedBox(height:5),Text(creationSummary(job),style:TextStyle(color:muted,fontSize:13))],
                const SizedBox(height:12),customDivider(),const SizedBox(height:8),
                stageRow('准备创作','创作主题与音乐描述',true,false),
                if(seed is Map||lyricJob||job['lyrics_origin']=='generated')stageRow('歌词创作','为你的故事写下歌词',!lyricJob,lyricJob,phase:job['phase']?.toString()),
                if(musicFlow)stageRow('音乐生成','旋律、编曲与演唱',job['phase']=='saving',!lyricJob&&job['phase']!='saving',phase:job['phase']?.toString()),
                if(musicFlow)stageRow('保存作品','准备你的专属音乐',false,job['phase']=='saving',phase:job['phase']?.toString()),
                if(['retry','queued','cancelling','submitting'].contains(job['phase']))Padding(padding:const EdgeInsets.symmetric(vertical:5),child:Text(job['phase']=='retry'?'连接暂时中断，请重新连接查看进度。':message,maxLines:3,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:12,color:muted)))
              ]),padding:const EdgeInsets.fromLTRB(15,10,15,10)),
              const SizedBox(height:15),
              if(retry)SizedBox(width:double.infinity,child:OutlinedButton(onPressed:()=>lyricJob?resumePending():monitorMusic(job),child:const Text('重新连接'))),
              SizedBox(width:double.infinity,height:52,child:FilledButton.icon(
                style:FilledButton.styleFrom(backgroundColor:accent,foregroundColor:Colors.white,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))),
                onPressed:()=>Navigator.pop(ctx),icon:const Icon(Icons.headphones_outlined,size:19),label:const Text('后台创作',style:TextStyle(fontSize:16,fontWeight:FontWeight.w500)))),
              const SizedBox(height:9),
              Text('不必在这里等待，回来就能查看创作结果。',textAlign:TextAlign.center,style:TextStyle(color:subtle,fontSize:12)),
              const SizedBox(height:12),
              HoldToCancel(key:ValueKey(job['id']),enabled:!cancelBusy&&job['phase']!='saving'&&job['phase']!='cancelling'&&job['submitted']!=false,label:cancelBusy||job['phase']=='cancelling'?'正在取消…':'长按 3 秒取消创作',onCancel:(){if(lyricJob){if(pending==job)unawaited(cancelPending());}else{unawaited(cancelMusic(job));}}),
              if(retry&&(job['submitted']==true||isLegacyWindowsJob(job)))TextButton(onPressed:()=>lyricJob?discardMissing():discardMusicRecord(job),child:const Text('移除创作记录'))
            ]else if(result!=null)...[
              Row(mainAxisAlignment:MainAxisAlignment.center,children:[Flexible(child:Text(result['name'].toString(),textAlign:TextAlign.center,style:TextStyle(fontSize:26,height:1.25,fontWeight:FontWeight.w600,color:heading))),IconButton(tooltip:'编辑歌名',onPressed:()=>action('rename',result,context),icon:Icon(Icons.edit_outlined,color:subtle,size:17))]),
              Row(mainAxisAlignment:MainAxisAlignment.center,children:[Flexible(child:Text(authorLabel(result),style:TextStyle(fontSize:15,color:muted))),IconButton(tooltip:'修改署名',onPressed:()=>editAuthor(result),icon:Icon(Icons.edit_outlined,color:subtle,size:15))]),
              Text(workVersion(result)+' · '+workDuration(result),textAlign:TextAlign.center,style:TextStyle(color:subtle,fontSize:13)),
              resultWave(result),
              musePrimary('立即试听',Icons.play_circle_outline,(){audition=result;Navigator.pop(ctx);}),
              const SizedBox(height:12),
              Row(children:[
                Expanded(child:museActionCard('分享作品',Icons.share_outlined,(){exportWork=result;shareVideo=true;Navigator.pop(ctx);},subtitle:'让朋友听见你的才华')),
                const SizedBox(width:12),
                Expanded(child:museActionCard('导出歌曲',Icons.download_outlined,(){exportWork=result;Navigator.pop(ctx);},subtitle:'收藏或发布你的音乐'))
              ]),
              const SizedBox(height:12),
              Row(mainAxisAlignment:MainAxisAlignment.center,children:[
                Flexible(child:customInlineAction('调整后再创作',(){exportWork=result;editResult=true;Navigator.pop(ctx);})),
                Text('  |  ',style:TextStyle(color:subtle)),Flexible(child:customInlineAction('创作下一首',(){continueMusic=true;Navigator.pop(ctx);}))
              ]),
              const SizedBox(height:8),savedNote('作品已自动保存'),
            ]else if(job['phase']=='failed')...[
              Text('这一次，旋律没能如约而至。',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:15)),
              const SizedBox(height:12),Text('但你的灵感还在，不妨再试一次。',textAlign:TextAlign.center,style:TextStyle(color:subtle,fontSize:15)),const SizedBox(height:24),
              customCard(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Row(children:[_MuseHomeIcon(icon:Icons.music_note_outlined,color:accent,size:20),const SizedBox(width:8),Expanded(child:Text(creationTitle(job),style:TextStyle(color:heading,fontSize:17,fontWeight:FontWeight.w500)))]),
                if(creationSummary(job).isNotEmpty)...[const SizedBox(height:10),Text(creationSummary(job),style:TextStyle(color:muted,fontSize:14))],
                const SizedBox(height:15),customDivider(),
                InkWell(onTap:()=>showDialog<void>(context:ctx,builder:(c)=>AlertDialog(title:const Text('创作失败原因'),content:SingleChildScrollView(child:SelectableText(friendlyCreationError(message))),actions:[TextButton(onPressed:()=>Navigator.pop(c),child:const Text('关闭'))])),
                  child:Padding(padding:const EdgeInsets.symmetric(vertical:13),child:Row(children:[
                    Icon(Icons.info_outline,color:muted,size:17),const SizedBox(width:8),Expanded(child:Text(lyricJob?'歌词创作失败':'音乐生成失败',style:TextStyle(color:muted,fontSize:14))),
                    Text('查看原因',style:TextStyle(color:subtle,fontSize:12)),Icon(Icons.chevron_right,color:subtle,size:18)
                  ])))
              ]),padding:const EdgeInsets.all(15)),const SizedBox(height:16),
              musePrimary('再试一次',Icons.refresh,(){failedJob=job;retryFailure=true;Navigator.pop(ctx);}),const SizedBox(height:12),
              SizedBox(width:double.infinity,height:54,child:TextButton(style:TextButton.styleFrom(backgroundColor:Colors.white,foregroundColor:accent,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))),onPressed:(){failedJob=job;editFailure=true;Navigator.pop(ctx);},child:const Text('调整创作内容',style:TextStyle(fontSize:16)))),
              TextButton(onPressed:(){continueMusic=true;Navigator.pop(ctx);},child:const Text('返回首页')),
              savedNote('你的灵感和创作内容都还在')
            ]else...[
              if(!success)Text(job['phase']=='failed'?friendlyCreationError(message):message,textAlign:TextAlign.center,maxLines:5,overflow:TextOverflow.ellipsis,style:TextStyle(color:muted)),
              const SizedBox(height:16),
              SizedBox(width:double.infinity,child:FilledButton(onPressed:(){if(success&&lyricJob&&job['draft_lyrics']!=true)viewLyrics=true;Navigator.pop(ctx);},child:Text(success&&lyricJob?'查看歌词':'关闭')))
            ],
          ]))));
        })
      ))));
    }finally{
      taskViewOpen=false;
      if(displayedId!=null)await acknowledgeCompletion(displayedId!);
    }
    if(!mounted)return;
    if(failedJob!=null){await handleFailedJob(failedJob!,retry:retryFailure&&!editFailure);}
    else if(exportWork!=null){
      setState((){tab=1;showingSettings=false;});
      await action(editResult?'recreate':shareVideo?'share_video':'export',exportWork!,context);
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
      if(viewLyrics&&lyricCompletionId==null&&lyricOutput.text.trim().isNotEmpty&&mounted)await showLyricResult();
    }
    if(mounted&&completionId!=null&&displayedId==null)WidgetsBinding.instance.addPostFrameCallback((_)=>presentCompletion());
    if(mounted&&lyricCompletionId!=null)WidgetsBinding.instance.addPostFrameCallback((_)=>presentLyricCompletion());
  }
  Future<void> cancelMusic(Map<String,dynamic> job)async{
    if(isTerminal(job)||cancellingMusic.contains(job))return;
    if(job['submitted']==false){notify('暂时无法确认创作状态，请先重新连接');return;}
    if(job['phase']=='saving'){notify('音乐已完成，正在保存作品');return;}
    if(!mounted||isTerminal(job)||job['phase']=='saving'||job['phase']=='cancelling'||!cancellingMusic.add(job))return;
    setState((){});AceApi? a;
    try{
      a=jobApi(job);
      final state=await a.cancel(job['id'] as String);
      if(!isTerminal(job)){
        if(state=='cancelled')await finishJob(job,'cancelled','已取消创作');
        else if(state=='cancelling'){updateJob(job,'正在取消创作…',phase:'cancelling');await saveMusicJobs();}
        if(!isTerminal(job)&&!monitoring.contains(job))unawaited(monitorMusic(job));
      }
    }catch(e){notify('暂时无法确认是否取消，请检查连接后重试。');}
    finally{a?.close();cancellingMusic.remove(job);if(mounted)setState((){});}
  }
  Future<void> discardMusicRecord(Map<String,dynamic> j)async{
    if(monitoring.contains(j)||isTerminal(j))return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('移除创作记录？'),content:const Text('只会移除手机上的记录，创作可能仍在继续。确认不再需要找回这次创作后再移除。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('返回')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('清除'))]));
    if(yes==true&&mounted&&!monitoring.contains(j)&&!isTerminal(j)){
      await finishJob(j,'discarded','已移除手机记录，无法确认创作是否停止');
    }
  }
  Future<void> cancelPending() async {
    final job=pending;
    if(job==null || cancelling)return;
    if(job['submitted']==false){notify('暂时无法确认创作状态，请先重新连接');return;}
    if(!mounted||pending!=job||isTerminal(job)||job['phase']=='cancelling')return;
    setState(()=>cancelling=true);
    AceApi? a;
    try {
      a=jobApi(job);
      final state=await a.cancel(job['id'] as String);
      if(!mounted)return;
      if(!isTerminal(job)){
        if(state=='cancelled'){await finishJob(job,'cancelled','已取消创作');}
        else if(state=='cancelling'){updateJob(job,'正在取消创作…',phase:'cancelling');await savePending(job);}
        else{updateJob(job,'创作已结束，请查看结果');}
      }
      if(!busy&&pending==job&&!isTerminal(job))await resumePending();
    }catch(e){notify('暂时无法确认是否取消，请检查连接后重试。');}
    finally{a?.close();if(mounted)setState(()=>cancelling=false);}
  }
  Future<void> discardMissing() async {
    final job=pending;if(job==null||busy)return;
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('移除创作记录？'),content:const Text('只会移除手机上的记录，创作可能仍在继续。请先确认创作已经停止。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('返回')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('清除'))]));
    if(yes==true&&mounted&&pending==job&&!busy){await finishJob(job,'discarded','已移除手机记录，无法确认创作是否停止');setState(()=>status='已移除创作记录');}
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
      if(index<0)throw const FileSystemException('找不到这首歌的音频文件');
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
    } catch(e) { notify(friendlyCreationError(e,fallback:'这首歌暂时无法播放，请重试。')); }
  }
  Future<void> skip(bool next) async{
    if(loadingPlayback)return;
    try{
      if(next && player.hasNext)await player.seekToNext();
      if(!next && player.hasPrevious)await player.seekToPrevious();
      await rememberPlayback();
    }catch(e){notify(friendlyCreationError(e,fallback:'暂时无法切换歌曲，请重试。'));}
  }
  Future<void> action(String action, Map<String,dynamic> w, BuildContext anchor) async {
    try {
      final box = anchor.findRenderObject() as RenderBox?;
      final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
      if(action=='share_video'){await showShareVideo(w);}
      else if(action=='export'){await showExport(w);}
      else if (action == 'share') {
        final f = await localFile(w);
        final ext = f.path.toLowerCase().endsWith('.wav') ? 'wav' : 'mp3';
        await Share.shareXFiles([XFile(f.path, mimeType: ext == 'wav' ? 'audio/wav' : 'audio/mpeg', name: '${w['name']}.$ext')],
          subject: w['name'].toString(), sharePositionOrigin: origin);
      } else if (action == 'detail') {
        await showPlayer(w);
      } else if (action == 'recreate') {
        if(taskActive) { notifyCreationBusy(); return; }
        final d=w['draft']; if(d is! Map) { notify('这首旧作品缺少原来的创作内容，无法直接再次创作'); return; }
        setState(() { applyDraft(Map<String,dynamic>.from(d)); creationGroup=workGroup(w); songName.text=w['name'].toString(); customCreation=true; tab=0; }); await saveDraft();
      } else if (action == 'lyrics') {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/muse_lyrics.txt');
        await f.writeAsString(lyricsForReading(w['lyrics']?.toString()??''));
        await Share.shareXFiles([XFile(f.path)], sharePositionOrigin: origin);
      } else if(action=='cover'){await changeCover(w);}
      else if(action=='author'){await editAuthor(w);}
      else if (action == 'rename') {
        if (!mounted) return;
        final c = TextEditingController(text: w['name'].toString());
        final name = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('重命名'), content: TextField(controller: c, autofocus: true,decoration:editorDecoration('输入作品名称')),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx,c.text.trim()),child: const Text('保存'))]));
        if (name != null && name.isNotEmpty && mounted) { setState(() => w['name']=name); await persist(); }
        await Future<void>.delayed(const Duration(milliseconds:350));c.dispose();
      } else if (action == 'delete') {
        if (!mounted) return;
        final yes = await showDialog<bool>(context: context,builder: (ctx)=>AlertDialog(
          title: const Text('删除这首作品？'),content:const Text('此版本的音乐将被移除，其他演绎版本仍会保留。'), actions: [
            TextButton(onPressed: ()=>Navigator.pop(ctx,false),child: const Text('取消')),
            FilledButton(style:FilledButton.styleFrom(backgroundColor:const Color(0xffb65e72)),onPressed: ()=>Navigator.pop(ctx,true),child: const Text('删除'))]));
        if (yes != true || !mounted) return;
        if(playbackQueue.any((item)=>item['file']==w['file'])){
          await player.stop();playbackQueue=[];playing=null;currentTrack.value=null;
          await prefs?.remove('last_playing');await prefs?.remove('last_position');
        }
        final f = await localFile(w); if(await f.exists()) await f.delete();
        if (mounted) setState(()=>works.remove(w)); await persist();
      }
    } catch(e) { notify(friendlyCreationError(e,fallback:'操作未完成，请再试一次。')); }
  }
  String authorLabel(Map<String,dynamic> w){final a=(w['author']??'').toString().trim();return a.isEmpty?'未署名':a;}
  String clock(Duration d)=>'${d.inMinutes.toString().padLeft(2,'0')}:${(d.inSeconds%60).toString().padLeft(2,'0')}';
  Future<void> showQueue()async{
    await showModalBottomSheet<void>(context:context,isScrollControlled:true,showDragHandle:true,backgroundColor:pageBg,builder:(c)=>SafeArea(child:ListView(shrinkWrap:true,padding:const EdgeInsets.fromLTRB(20,0,20,16),children:[
      sheetHeading('播放队列'),
      for(final item in playbackQueue)Padding(padding:const EdgeInsets.only(bottom:8),child:Material(
        color:item['file']==playing?tint:Colors.white,borderRadius:BorderRadius.circular(15),
        child:ListTile(shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(15)),leading:musicBadge(size:38),
          title:Text(item['name'].toString(),maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500)),
          subtitle:Text(workVersion(item),maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:muted,fontSize:12)),
          trailing:Icon(item['file']==playing?Icons.graphic_eq:Icons.play_circle_outline,color:accent),
          onTap:(){Navigator.pop(c);if(item['file']!=playing)unawaited(play(item));})))
    ])));
  }
  Future<void> showFullLyrics(BuildContext context,Map<String,dynamic> initial) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(builder:(route)=>Scaffold(
      backgroundColor:pageBg,
      appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,
        automaticallyImplyLeading:false,leadingWidth:104,
        leading:TextButton.icon(
          onPressed:()=>Navigator.pop(route),
          style:TextButton.styleFrom(foregroundColor:accent,padding:const EdgeInsets.symmetric(horizontal:8)),
          icon:const Icon(Icons.chevron_left,size:20),
          label:const Text('返回播放',style:TextStyle(fontSize:13))),
        title:Text('完整歌词',style:TextStyle(color:heading,fontSize:17,fontWeight:FontWeight.w500)),
        actions:[IconButton(tooltip:'关闭歌词',onPressed:()=>Navigator.pop(route),icon:Icon(Icons.close,color:muted,size:22))]),
      body:ValueListenableBuilder<Map<String,dynamic>?>(valueListenable:currentTrack,builder:(c,track,_){
        final item=track??initial;
        final plain=lyricsForReading((item['lyrics']??'').toString());
        return SafeArea(child:ListView(key:ValueKey(item['file']),padding:const EdgeInsets.fromLTRB(24,18,24,28),children:[
          Text(item['name'].toString(),textAlign:TextAlign.center,style:TextStyle(color:heading,fontSize:23,height:1.3,fontWeight:FontWeight.w600)),
          const SizedBox(height:6),
          Text(workVersion(item),textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:13)),
          const SizedBox(height:18),
          customCard(SizedBox(width:double.infinity,child:SelectableText(plain.isEmpty?'暂无歌词':plain,textAlign:TextAlign.center,style:TextStyle(fontSize:16,height:2,letterSpacing:.15,color:heading))),padding:const EdgeInsets.symmetric(horizontal:16,vertical:22))
        ]));
      })
    )));
  }
  Future<void> showPlayer(Map<String,dynamic> w) async {
    if(playing!=w['file']) { unawaited(play(w)); }
    await Navigator.push<void>(context,MaterialPageRoute(builder:(ctx)=>Scaffold(
      backgroundColor:pageBg,
      appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,
        leading:IconButton(onPressed:()=>Navigator.pop(ctx),icon:Icon(Icons.keyboard_arrow_down,color:muted,size:24)),
        title:Text('正在播放',style:TextStyle(color:muted,fontSize:17,fontWeight:FontWeight.w400)),
        actions:[IconButton(onPressed:()=>showShareVideo(currentTrack.value??w),icon:Icon(Icons.share_outlined,color:accent))]),
      body:ValueListenableBuilder<Map<String,dynamic>?>(valueListenable:currentTrack,builder:(context,track,_){
        final item=track??w;
        final plain=lyricsForReading((item['lyrics']??'').toString());
        final lines=plain.split('\n').where((v)=>v.trim().isNotEmpty).take(3).join('\n');
        return SafeArea(child:Padding(padding:const EdgeInsets.fromLTRB(20,6,20,8),child:Column(children:[
          Expanded(child:LayoutBuilder(builder:(c,box){
            final scale=MediaQuery.textScalerOf(c);
            final titleStyle=TextStyle(fontSize:26,height:1.25,fontWeight:FontWeight.w600,color:heading);
            final versionStyle=TextStyle(fontSize:14,color:muted);
            final lyricStyle=TextStyle(fontSize:15,height:1.75,color:muted);
            double textHeight(String value,TextStyle style,int maxLines){
              final painter=TextPainter(text:TextSpan(text:value,style:style),textDirection:Directionality.of(c),textScaler:scale,maxLines:maxLines,ellipsis:'…')..layout(maxWidth:box.maxWidth);
              final height=painter.height;painter.dispose();return height;
            }
            final title=item['name'].toString();
            final version=workVersion(item);
            final reserve=44.0+textHeight(title,titleStyle,2)+textHeight(version,versionStyle,1)
              +(plain.isEmpty?textHeight('纯音乐',lyricStyle,1):textHeight(lines,lyricStyle,3)+math.max(40.0,scale.scale(14)*1.5));
            final diameter=math.min(math.min(box.maxWidth*.85,290.0),math.max(84.0,box.maxHeight-reserve));
            return SingleChildScrollView(child:ConstrainedBox(constraints:BoxConstraints(minHeight:box.maxHeight),child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
          Center(child:StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,state){
            final spinning=state.data?.playing==true&&state.data?.processingState!=ProcessingState.completed;
            return SizedBox(key:const ValueKey('muse-player-record'),width:diameter,height:diameter,child:DecoratedBox(decoration:BoxDecoration(shape:BoxShape.circle,boxShadow:[BoxShadow(color:heading.withValues(alpha:.12),blurRadius:18,offset:const Offset(0,8))]),child:_VinylRecord(key:ValueKey(item['file']),spinning:spinning,cover:workCover(item,compact:true,showTitle:false))));
          })),
          const SizedBox(height:14),
          Text(title,maxLines:2,overflow:TextOverflow.ellipsis,textAlign:TextAlign.center,style:titleStyle),
          const SizedBox(height:5),Text(version,maxLines:1,overflow:TextOverflow.ellipsis,textAlign:TextAlign.center,style:versionStyle),
          const SizedBox(height:15),
          if(plain.isEmpty)Center(child:Text('纯音乐',style:lyricStyle))else...[
            Text(lines,maxLines:3,overflow:TextOverflow.ellipsis,textAlign:TextAlign.center,style:lyricStyle),
            Center(child:customInlineAction('查看完整歌词',()=>showFullLyrics(ctx,item))),
          ],
          const SizedBox(height:4),
            ])));
          })),
          const SizedBox(height:4),
          StreamBuilder<Duration>(stream:player.positionStream,builder:(c,s){
            final total=player.duration??Duration.zero;
            final pos=s.data??Duration.zero;
            return Column(children:[
              SliderTheme(data:SliderTheme.of(c).copyWith(activeTrackColor:accent,inactiveTrackColor:tint,thumbColor:accent,trackHeight:4,thumbShape:const RoundSliderThumbShape(enabledThumbRadius:6)),child:Slider(value:pos.inMilliseconds.clamp(0,total.inMilliseconds).toDouble(),max:math.max(1,total.inMilliseconds).toDouble(),onChanged:total>Duration.zero?(v)=>player.seek(Duration(milliseconds:v.toInt())):null)),
              Row(mainAxisAlignment:MainAxisAlignment.spaceBetween,children:[Text(clock(pos),style:TextStyle(color:subtle,fontSize:12,fontFeatures:const [ui.FontFeature.tabularFigures()])),Text(clock(total),style:TextStyle(color:subtle,fontSize:12))])]);
          }),
          const SizedBox(height:8),
          StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>Row(key:const ValueKey('muse-player-controls'),mainAxisAlignment:MainAxisAlignment.spaceEvenly,children:[
            StatefulBuilder(builder:(c,update)=>IconButton(tooltip:playMode,onPressed:()async{
              const modes=['顺序播放','列表循环','随机播放','单曲循环'];await setPlayMode(modes[(modes.indexOf(playMode)+1)%modes.length]);if(c.mounted)update((){});
            },icon:Icon(playMode=='随机播放'?Icons.shuffle:playMode=='单曲循环'?Icons.repeat_one:Icons.repeat,color:muted,size:22))),
            IconButton(onPressed:player.hasPrevious?()=>skip(false):null,icon:Icon(Icons.skip_previous_outlined,color:accent,size:28)),
            SizedBox(width:66,height:66,child:IconButton.filled(style:IconButton.styleFrom(backgroundColor:accent,foregroundColor:Colors.white),onPressed:()=>play(item),icon:Icon(s.data?.playing==true&&s.data?.processingState!=ProcessingState.completed?Icons.pause_circle_outline:Icons.play_circle_outline,size:31))),
            IconButton(onPressed:player.hasNext?()=>skip(true):null,icon:Icon(Icons.skip_next_outlined,color:accent,size:28)),
            IconButton(tooltip:'播放队列',onPressed:showQueue,icon:Icon(Icons.queue_music,color:muted,size:22))
          ]))
        ])));
      })
    )));
  }
  Widget stageRow(String name,String desc,bool done,bool active,{String? phase}){
    final state=done?'已完成':phase=='queued'?'排队中':phase=='retry'?'待恢复':phase=='cancelling'?'取消中':phase=='submitting'?'提交中':'进行中';
    return Padding(padding:const EdgeInsets.symmetric(vertical:10),child:Row(children:[
      SizedBox(width:20,height:20,child:done?Icon(Icons.check_circle_outline,color:accent,size:19):
        active?CircularProgressIndicator(strokeWidth:1.5,color:accent,backgroundColor:tint):
        Center(child:Container(width:17,height:17,decoration:BoxDecoration(shape:BoxShape.circle,color:const Color(0xffd6cbe5))))),
      const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(name,style:TextStyle(color:done||active?heading:subtle,fontSize:15,fontWeight:FontWeight.w500)),
        const SizedBox(height:4),Text(desc,style:TextStyle(color:subtle,fontSize:12))
      ])),if(done||active)Text(state,style:TextStyle(color:done?muted:accent,fontSize:12))
    ]));
  }
  Future<void> handleFailedJob(Map<String,dynamic> job,{required bool retry})async{
    if(taskActive){notifyCreationBusy();return;}
    final quick=job['quick_music'];final d=job['draft']??(quick is Map?quick['draft']:null);
    if(d is Map){setState((){applyDraft(Map<String,dynamic>.from(d));tab=0;customCreation=true;});await saveDraft();if(retry){if(quick is Map){final q=Map<String,dynamic>.from(quick)..['id']=newRequestId()..['submitted']=false;await generateLyrics(quick:q);}else{await generate();}}}
    else if(job['kind']=='lyrics'){final p=Map<String,dynamic>.from(job['payload'] as Map);if(job['draft_lyrics']==true){setState((){tab=0;customCreation=true;});if(retry)await generateLyrics(draftRequest:p);}else{setState((){tab=2;lyricTopic.text=p['prompt'].toString();});if(retry)await generateLyrics();}}
  }
  Future<void> editAuthor(Map<String,dynamic> w)async{
    var value=(w['author']??'').toString();
    final result=await showDialog<String>(context:context,builder:(c)=>AlertDialog(title:const Text('修改署名'),content:TextFormField(initialValue:value,maxLength:60,onChanged:(v)=>value=v,decoration:editorDecoration('输入你的名字')),actions:[TextButton(onPressed:()=>Navigator.pop(c),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(c,value.trim()),child:const Text('保存'))]));
    if(result!=null&&mounted){setState(()=>w['author']=result);await persist();}
  }
  int coverTheme(Map<String,dynamic> w){
    final chosen=w['cover_theme'];
    if(chosen is int&&chosen>=0&&chosen<3)return chosen;
    final group=workGroup(w);
    return group.codeUnits.fold<int>(0,(a,b)=>a+b)%3;
  }
  Widget workCover(Map<String,dynamic> w,{bool compact=false,bool showTitle=true}){
    final cover=w['cover']?.toString();
    final art=_WorkCover(name:w['name'].toString(),author:authorLabel(w),compact:compact,theme:coverTheme(w),showTitle:showTitle);
    if(cover!=null&&cover.isNotEmpty)return ClipRRect(borderRadius:BorderRadius.circular(compact?10:15),child:Image.file(File(cover),fit:BoxFit.cover,errorBuilder:(_,e,st)=>art));
    return art;
  }
  Future<void> changeCover(Map<String,dynamic> w)async{
    final choice=await showModalBottomSheet<int>(context:context,showDragHandle:true,backgroundColor:pageBg,builder:(c)=>SafeArea(child:Padding(padding:const EdgeInsets.fromLTRB(20,8,20,20),child:Column(mainAxisSize:MainAxisSize.min,children:[
      sheetHeading('更换作品封面'),
      const SizedBox(height:4),
      Row(children:[for(var i=0;i<3;i++)...[
        if(i>0)const SizedBox(width:10),
        Expanded(child:InkWell(onTap:()=>Navigator.pop(c,i),child:Column(children:[
          AspectRatio(aspectRatio:1,child:Container(decoration:BoxDecoration(border:Border.all(color:coverTheme(w)==i&&w['cover']==null?accent:Colors.transparent,width:2),borderRadius:BorderRadius.circular(12)),child:_WorkCover(name:w['name'].toString(),author:authorLabel(w),compact:true,theme:i))),
          const SizedBox(height:7),Text(['梦幻月夜','山野静谧','暖色暮光'][i],style:TextStyle(fontSize:12,color:coverTheme(w)==i&&w['cover']==null?accent:muted,fontWeight:coverTheme(w)==i&&w['cover']==null?FontWeight.w600:FontWeight.w400))
        ])))
      ]]),
      const SizedBox(height:16),
      SizedBox(width:double.infinity,height:47,child:TextButton.icon(style:TextButton.styleFrom(backgroundColor:Colors.white,foregroundColor:accent,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(15))),onPressed:()=>Navigator.pop(c,3),icon:const Icon(Icons.add_photo_alternate_outlined,size:20),label:const Text('从照片选择')))
    ]))));
    if(!mounted||choice==null)return;
    try{
      if(choice==3){
        final path=await MuseMedia.pickCover(w['file'].toString());if(path==null||!mounted)return;
        setState(()=>w['cover']=path);
      }else{
        setState((){w['cover_theme']=choice;w.remove('cover');});
      }
      await persist();
    }catch(e){notify(friendlyCreationError(e,fallback:'暂时无法更换封面，请重试。'));}
  }
  Future<void> showShareVideo(Map<String,dynamic> w)async{
    try{final file=await localFile(w);if(!mounted)return;await Navigator.push<void>(context,MaterialPageRoute(builder:(_)=>ShareVideoPage(work:w,file:file,cover:workCover(w),positions:player.positionStream,previewClip:(start,length)async{
      if(playing!=w['file'])await loadQueue(w);
      await player.seek(Duration(milliseconds:(start*1000).round()));unawaited(player.play());
    },stopPreview:()=>player.pause())));}catch(e){notify(friendlyCreationError(e,fallback:'暂时无法分享这首作品，请重试。'));}
  }
  Future<void> showExport(Map<String,dynamic> w)async{
    try{final file=await localFile(w);if(!mounted)return;await Navigator.push<void>(context,MaterialPageRoute(builder:(_)=>ExportPage(work:w,file:file,cover:workCover(w))));}catch(e){notify(friendlyCreationError(e,fallback:'暂时无法导出作品，请重试。'));}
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
      enabled: !taskActive, style: TextStyle(fontSize: 14, height: 1.45, color: ink),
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
      borderRadius:BorderRadius.circular(18),onTap:taskActive?notifyCreationBusy:(){
        idea.text=item.$4;FocusManager.instance.primaryFocus?.unfocus();
      },child:Padding(padding:const EdgeInsets.all(12),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        _MuseHomeIcon(icon:item.$3,color:color,size:21),const SizedBox(height:11),
        Text(item.$1,style:TextStyle(fontSize:16,fontWeight:FontWeight.w500,color:color)),
        const SizedBox(height:5),Text(item.$2,style:TextStyle(fontSize:12,color:color))
      ]))));
  }
  Widget ideaPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,
    padding:const EdgeInsets.fromLTRB(20,4,20,6),children:[
      homeCreationStatus(),
      const _MuseBanner(),
      const SizedBox(height:12),
      Container(decoration:BoxDecoration(color:panelBg,borderRadius:BorderRadius.circular(22)),
        padding:const EdgeInsets.fromLTRB(16,15,16,12),child:Column(children:[
          TextField(key:const ValueKey('idea-input'),controller:idea,enabled:!taskActive,minLines:2,maxLines:4,maxLength:500,
            onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),
            style:TextStyle(fontSize:16,height:1.5,color:ink),
            decoration:InputDecoration(hintText:'此刻，你想表达什么……',hintStyle:TextStyle(color:subtle,fontSize:16),isDense:true,contentPadding:EdgeInsets.zero,filled:false,border:InputBorder.none,counterText:'')),
          const SizedBox(height:3),
          Row(children:[Expanded(child:Text('一句话开始创作',style:TextStyle(fontSize:13,color:muted))),
            ValueListenableBuilder<TextEditingValue>(valueListenable:idea,builder:(c,value,_)=>IconButton.filled(
              tooltip:'开始灵感创作',onPressed:taskActive?notifyCreationBusy:!ready||value.text.trim().isEmpty?null:generateIdea,
              style:IconButton.styleFrom(backgroundColor:accent,foregroundColor:Colors.white,disabledBackgroundColor:accent,disabledForegroundColor:Colors.white,minimumSize:const Size(40,40),maximumSize:const Size(40,40),padding:EdgeInsets.zero,tapTargetSize:MaterialTapTargetSize.shrinkWrap),icon:const Icon(Icons.arrow_upward_rounded,size:20)))])
        ])),
      const SizedBox(height:10),
      Row(children:[Expanded(child:Text('寻找一点灵感',style:TextStyle(fontSize:19,fontWeight:FontWeight.w600,color:heading))),
        TextButton.icon(style:TextButton.styleFrom(foregroundColor:accent,minimumSize:const Size(0,36),padding:const EdgeInsets.symmetric(horizontal:2),tapTargetSize:MaterialTapTargetSize.shrinkWrap),onPressed:()=>setState(()=>inspirationPage=(inspirationPage+1)%inspirations.length),icon:const Icon(Icons.refresh,size:15),label:const Text('换一组'))]),
      const SizedBox(height:6),
      for(var row=0;row<2;row++)...[
        Row(crossAxisAlignment:CrossAxisAlignment.start,children:[Expanded(child:inspirationTile(inspirations[inspirationPage][row*2],row*2)),const SizedBox(width:9),Expanded(child:inspirationTile(inspirations[inspirationPage][row*2+1],row*2+1))]),const SizedBox(height:9)
      ],
      ListTile(dense:true,minTileHeight:44,minVerticalPadding:0,horizontalTitleGap:9,contentPadding:const EdgeInsets.symmetric(horizontal:2),leading:Icon(Icons.tune,color:accent,size:21),title:Text('自定义创作',style:TextStyle(fontSize:16,fontWeight:FontWeight.w500,color:heading)),
        trailing:Icon(Icons.chevron_right,color:subtle,size:20),onTap:()=>setState(()=>customCreation=true)),
    ]);
  Widget createPage()=>customCreation?customPage():ideaPage();
  // Custom creation uses its own compact form controls, leaving other pages unchanged.
  Widget customField(TextEditingController controller,String hint,{int lines=3,int? limit,EdgeInsets padding=const EdgeInsets.all(13),bool embedded=false,ValueChanged<String>? onChanged}) =>
    TextField(key:PageStorageKey<TextEditingController>(controller),controller:controller,onChanged:onChanged,minLines:lines,maxLines:lines,maxLength:limit,
      enabled:!taskActive||(inlineDraftWriting&&(controller==songName||controller==author)),onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),
      textInputAction:lines>1?TextInputAction.newline:TextInputAction.done,
      onSubmitted:(_)=>FocusManager.instance.primaryFocus?.unfocus(),
      style:TextStyle(fontSize:15,height:1.55,color:ink),
      decoration:InputDecoration(hintText:hint,hintStyle:TextStyle(color:subtle,fontSize:14,height:1.45),
        filled:!embedded,fillColor:Colors.white,isDense:true,contentPadding:padding,counterText:'',
        border:OutlineInputBorder(borderRadius:BorderRadius.circular(18),borderSide:BorderSide.none)));
  Widget customCard(Widget child,{EdgeInsets padding=const EdgeInsets.symmetric(horizontal:12,vertical:6),bool polish=true}) =>
    Container(decoration:BoxDecoration(color:Colors.white,borderRadius:BorderRadius.circular(18)),
      foregroundDecoration:polish?BoxDecoration(borderRadius:BorderRadius.circular(18),border:Border.all(color:const Color(0xffeee9f4),width:.65)):null,
      padding:padding,child:child);
  Widget customLabel(String label,{Widget? trailing})=>Padding(
    padding:const EdgeInsets.only(bottom:8),child:Row(children:[
      Expanded(child:Text(label,style:TextStyle(fontSize:16,fontWeight:FontWeight.w600,color:heading))),
      if(trailing!=null)trailing
    ]));
  Widget customChip(String label,bool selected,VoidCallback? tap,{bool mode=false}) =>
    Semantics(button:true,selected:selected,child:Material(color:selected?accent:mode?Colors.transparent:tint,
      borderRadius:BorderRadius.circular(mode?12:24),child:InkWell(
        borderRadius:BorderRadius.circular(mode?12:24),
        onTap:tap==null?null:(){FocusManager.instance.primaryFocus?.unfocus();if(!selected)unawaited(HapticFeedback.selectionClick());tap();},
        child:Padding(padding:EdgeInsets.symmetric(vertical:mode?9:8,horizontal:3),
          child:Center(child:Text(label,style:TextStyle(fontSize:14,fontWeight:selected?FontWeight.w600:FontWeight.w400,color:selected?Colors.white:muted)))))));
  Widget customInlineAction(String label,VoidCallback? tap,{IconData? icon})=>TextButton(
    style:TextButton.styleFrom(foregroundColor:accent,minimumSize:const Size(44,40),
      padding:const EdgeInsets.symmetric(horizontal:2),tapTargetSize:MaterialTapTargetSize.shrinkWrap),
    onPressed:tap,child:Row(mainAxisSize:MainAxisSize.min,children:[
      if(icon!=null)...[_MuseHomeIcon(icon:icon,color:tap==null?subtle:accent,size:17),const SizedBox(width:6)],
      Text(label,style:const TextStyle(fontSize:14,fontWeight:FontWeight.w400))
    ]));
  Widget sheetHeading(String label)=>Padding(
    padding:const EdgeInsets.fromLTRB(0,5,0,14),
    child:Text(label,textAlign:TextAlign.center,style:TextStyle(color:heading,fontSize:19,fontWeight:FontWeight.w600)));
  Widget sheetChoice(String label,bool selected,VoidCallback onTap,{IconData? icon})=>Padding(
    padding:const EdgeInsets.only(bottom:6),child:Material(
      color:selected?tint:Colors.white,borderRadius:BorderRadius.circular(14),
      child:InkWell(borderRadius:BorderRadius.circular(14),onTap:onTap,child:Padding(
        padding:const EdgeInsets.symmetric(horizontal:14,vertical:13),child:Row(children:[
          if(icon!=null)...[Icon(icon,color:selected?accent:muted,size:19),const SizedBox(width:10)],
          Expanded(child:Text(label,style:TextStyle(color:selected?accent:heading,fontSize:15,fontWeight:selected?FontWeight.w600:FontWeight.w400))),
          if(selected)Icon(Icons.check_circle_outline,color:accent,size:20)
        ])))));
  InputDecoration editorDecoration(String hint)=>InputDecoration(
    hintText:hint,hintStyle:TextStyle(color:subtle,fontSize:15),
    filled:true,fillColor:Colors.white,contentPadding:const EdgeInsets.all(16),
    border:OutlineInputBorder(borderRadius:BorderRadius.circular(18),borderSide:BorderSide.none),
    enabledBorder:OutlineInputBorder(borderRadius:BorderRadius.circular(18),borderSide:const BorderSide(color:Color(0xffeee9f4))),
    focusedBorder:OutlineInputBorder(borderRadius:BorderRadius.circular(18),borderSide:const BorderSide(color:Color(0xffbda5e1),width:1)));
  Future<void> customSelect<T>(String label,T value,List<T> values,String Function(T) display,ValueChanged<T> onChange,{bool allowInline=false})async {
    if(taskActive&&!(allowInline&&inlineDraftWriting))return;
    FocusManager.instance.primaryFocus?.unfocus();
    final next=await showModalBottomSheet<T>(context:context,isScrollControlled:true,showDragHandle:true,backgroundColor:pageBg,
      builder:(c)=>SafeArea(child:ListView(shrinkWrap:true,padding:const EdgeInsets.fromLTRB(20,0,20,12),children:[
        sheetHeading(label),
        for(final v in values)sheetChoice(display(v),v==value,()=>Navigator.pop(c,v))
      ])));
    if(next!=null&&mounted&&(!taskActive||(allowInline&&inlineDraftWriting))){if(next!=value)unawaited(HapticFeedback.selectionClick());onChange(next);}
  }
  String customDurationLabel(int v)=>v<60?'$v 秒':'${v~/60} 分钟';
  Widget customOption(IconData icon,String label,String value,VoidCallback? tap)=>InkWell(
    onTap:tap,borderRadius:BorderRadius.circular(10),child:Padding(
      padding:const EdgeInsets.symmetric(vertical:13,horizontal:1),child:Row(children:[
        _MuseHomeIcon(icon:icon,color:muted,size:19),const SizedBox(width:10),
        Expanded(child:Text(label,style:TextStyle(fontSize:16,fontWeight:FontWeight.w500,color:heading))),
        Flexible(child:Text(value,maxLines:1,overflow:TextOverflow.ellipsis,textAlign:TextAlign.right,style:TextStyle(fontSize:15,fontWeight:FontWeight.w500,color:muted))),const SizedBox(width:7),
        Icon(Icons.chevron_right,color:subtle,size:18)
      ])));
  Widget customDivider()=>const Divider(height:1,thickness:0.7,color:Color(0xffeee8f3));
  Future<void> editTemplatePrompt()async{
    if(taskActive||!templateMode||prompt.text.trim().isEmpty)return;
    final originalId=templateId, originalTopic=themeTopic.text.trim();
    var value=chineseDescription.isNotEmpty?chineseDescription:templateDescription(selectedTemplate??{'name':'音乐','tags':[]},originalTopic,{});
    final before=value;
    final saved=await Navigator.push<String>(context,MaterialPageRoute(builder:(ctx)=>Scaffold(
      backgroundColor:pageBg,
      appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,
        title:Text('音乐描述',style:TextStyle(color:heading,fontWeight:FontWeight.w500,fontSize:18)),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx,value),child:const Text('完成'))]),
      body:SafeArea(child:Padding(padding:const EdgeInsets.all(20),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('你可以调整想要的音乐感觉。',style:TextStyle(color:muted,fontSize:13)),
        const SizedBox(height:10),
        Expanded(child:TextFormField(initialValue:value,maxLines:null,expands:true,
          textAlignVertical:TextAlignVertical.top,style:TextStyle(fontSize:15,height:1.6,color:ink),
          onChanged:(v)=>value=v,decoration:editorDecoration('描述你想要的音乐感觉……')))
      ]))))));
    if(!mounted||saved==null||taskActive||!templateMode||templateId!=originalId||themeTopic.text.trim()!=originalTopic)return;
    if(saved.trim().isEmpty){notify('音乐描述不能为空');return;}
    if(saved.trim()==before.trim())return;
    setState((){chineseDescription=saved.trim();prompt.text=prompt.text.split('\nUser music direction:').first+'\nUser music direction: '+chineseDescription;});
    await saveDraft();
  }
  Widget templatePromptPreview()=>AnimatedBuilder(
    animation:Listenable.merge([themeTopic,prompt]),builder:(context,_) {
      final current=prompt.text.trim().isNotEmpty&&composedTopic==themeTopic.text.trim()&&composedId==templateId&&templateId!=null;
      return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
        customLabel('音乐描述',trailing:Text(current?'已为你搭配':'待完善',style:TextStyle(color:subtle,fontSize:12))),
        customCard(Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          Padding(padding:const EdgeInsets.only(top:8,bottom:3),child:Text(
            current?(chineseDescription.isNotEmpty?chineseDescription:templateDescription(selectedTemplate??{'name':'音乐','tags':[]},themeTopic.text.trim(),{})):'写下主题，让我们为你搭配音乐……',
            maxLines:3,overflow:TextOverflow.ellipsis,
            style:TextStyle(fontSize:14,height:1.5,color:current?ink:subtle))),
          Align(alignment:Alignment.centerRight,child:customInlineAction(
            '编辑音乐描述',current&&!taskActive?editTemplatePrompt:null))
        ]))
      ]);
    });
  Widget customPage()=>ListView(
    keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,
    padding:const EdgeInsets.fromLTRB(20,4,20,12),children:[
      Row(children:[
        SizedBox(width:48,child:IconButton(tooltip:'返回灵感创作',onPressed:closeCustomCreation,icon:Icon(Icons.arrow_back_ios_new,size:17,color:heading))),
        Expanded(child:Text('自定义创作',textAlign:TextAlign.center,style:TextStyle(fontSize:20,fontWeight:FontWeight.w600,color:heading))),
        SizedBox(width:48,child:TextButton(style:TextButton.styleFrom(padding:EdgeInsets.zero,foregroundColor:muted),onPressed:taskActive?null:newDraft,child:const Text('重置')))
      ]),
      const SizedBox(height:10),
      Container(padding:const EdgeInsets.all(4),
        decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(16)),
        child:Row(children:[
          Expanded(child:customChip('模板创作',templateMode,taskActive?null:()=>switchCreationMode(true),mode:true)),
          Expanded(child:customChip('自由创作',!templateMode,taskActive?null:()=>switchCreationMode(false),mode:true))
        ])),
      const SizedBox(height:14),
      if(templateMode)...[
        customLabel('创作模板',trailing:templates.isEmpty?customInlineAction('刷新',loadingTemplates||taskActive?null:refreshTemplates,icon:Icons.refresh):null),
        customCard(InkWell(borderRadius:BorderRadius.circular(12),onTap:taskActive?null:selectTemplate,
          child:Padding(padding:const EdgeInsets.symmetric(vertical:7),child:Row(children:[
            if(selectedTemplate!=null)templateIcon(selectedTemplate!)else musicBadge(),
            const SizedBox(width:10),Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text(templateTitle,style:TextStyle(color:heading,fontSize:16,fontWeight:FontWeight.w500)),
              const SizedBox(height:4),
              Text(selectedTemplate?['scene']?.toString()??(loadingTemplates?'正在读取模板…':templates.isEmpty?'暂时没有可用模板':'${templates.length} 套创作灵感 · 一键选用'),
                style:TextStyle(fontSize:12,color:muted),maxLines:2,overflow:TextOverflow.ellipsis)
            ])),Icon(Icons.keyboard_arrow_down,color:accent,size:20)
          ])))),
        if(templateStatus.isNotEmpty)Padding(padding:const EdgeInsets.only(top:6),child:Text(templateStatus,style:TextStyle(color:subtle,fontSize:11))),
        const SizedBox(height:14),customLabel('创作主题'),
        customCard(Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
          customField(themeTopic,'描述你的主题、故事或此刻的心情……',lines:3,limit:100,embedded:true,padding:const EdgeInsets.symmetric(vertical:7)),
          Align(alignment:Alignment.centerRight,child:customInlineAction(preparingTemplate?'正在完善…':'智能完善',taskActive?notifyCreationBusy:()=>unawaited(prepareComposition()),icon:Icons.auto_fix_high_outlined))
        ])),
        const SizedBox(height:14),templatePromptPreview(),

      ]else...[
        customLabel('音乐描述'),
        customField(prompt,'描述你的主题、故事或此刻的心情……',lines:3,limit:500),
        const SizedBox(height:14),
        customLabel('音乐风格',trailing:Text('可多选',style:TextStyle(fontSize:12,color:subtle))),
        LayoutBuilder(builder:(context,c)=>Wrap(spacing:8,runSpacing:8,children:styles.map((v)=>SizedBox(
          width:(c.maxWidth-24)/4,child:customChip(v,selectedStyles.contains(v),taskActive?null:()=>setState(()=>toggleStyle(v))))).toList())),
        if(selectedStyles.contains('自定义'))...[const SizedBox(height:8),customField(custom,'输入音乐风格',lines:1)]
      ],
      const SizedBox(height:13),
      customLabel('歌词',trailing:Row(mainAxisSize:MainAxisSize.min,children:[
        Text('纯音乐',style:TextStyle(fontSize:14,color:muted)),const SizedBox(width:8),
        SizedBox(width:44,height:32,child:Center(child:Transform.scale(scale:.82,child:CupertinoSwitch(
          value:instrumental,activeTrackColor:accent,inactiveTrackColor:const Color(0xffded8e8),
          onChanged:taskActive?null:(v)=>setState((){instrumental=v;if(v)aiLyricsSelected=false;scheduleDraft();})))))
      ])),
      if(!instrumental)...[
        customCard(Column(children:[
          if(inlineDraftWriting)SizedBox(height:112,child:Center(child:Column(mainAxisSize:MainAxisSize.min,children:[
            if(!inlineDraftRetry)...[
              Semantics(label:'正在写词',child:MediaQuery.of(context).disableAnimations?Icon(Icons.graphic_eq,color:accent,size:28):SizedBox(height:30,child:FittedBox(fit:BoxFit.scaleDown,child:MuseWave(color:accent)))),
              const SizedBox(height:10),Text('正在为你写词',style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w600)),
              const SizedBox(height:5),Text('让文字，慢慢有了旋律。',style:TextStyle(color:muted,fontSize:12))
            ]else...[
              Icon(Icons.cloud_off_outlined,color:muted,size:22),
              const SizedBox(height:7),Text('连接暂时中断',style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500)),
              TextButton(onPressed:resumePending,child:const Text('重新连接'))
            ]
          ])))else customField(lyrics,aiLyricsSelected?'让 AI 为你的故事写词……':templateMode?'根据主题和模板生成专属歌词……':'写下自己的歌词，或者交给 AI……',lines:4,embedded:true,padding:const EdgeInsets.fromLTRB(0,7,0,9),onChanged:(_){if(aiLyricsSelected||inlineLyricNote.isNotEmpty)setState((){aiLyricsSelected=false;inlineLyricNote='';});scheduleDraft();}),
          customDivider(),
          Row(children:[
            customInlineAction(inlineDraftWriting?'正在写词…':lyrics.text.trim().isEmpty?'AI 帮我写':'重新写一版',inlineDraftWriting?null:toggleAiLyrics,icon:Icons.auto_awesome_outlined),
            const Spacer(),customInlineAction('全屏编辑',taskActive?null:editLyrics)
          ]),
          if(!inlineDraftWriting&&inlineLyricNote.isNotEmpty)Padding(padding:const EdgeInsets.only(bottom:8),child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(inlineLyricNote=='歌词已写好'?Icons.check_circle_outline:Icons.info_outline,color:muted,size:15),const SizedBox(width:5),Flexible(child:Text(inlineLyricNote,style:TextStyle(color:muted,fontSize:12)))])),
          if(previousLyrics!=null&&previousLyrics!.trim().isNotEmpty)customInlineAction('恢复上一版歌词',taskActive?null:(){setState((){final old=lyrics.text;lyrics.text=previousLyrics!;previousLyrics=old;aiLyricsSelected=false;inlineLyricNote='已恢复上一版歌词';});scheduleDraft();})
        ])),
      ],
      const SizedBox(height:14),customLabel('演绎方式'),
      customCard(Column(children:[
        if(!instrumental)...[
          customOption(Icons.mic_none,'演唱声音',voice,taskActive&&!inlineDraftWriting?null:()=>customSelect<String>('演唱声音',voice,['自动','男声','女声','男女合唱'],(v)=>v,(v)=>setState((){voice=v;scheduleDraft();}),allowInline:true)),
          customDivider()
        ],
        customOption(Icons.schedule,'歌曲时长',customDurationLabel(duration),taskActive&&!inlineDraftWriting?null:()=>customSelect<int>('歌曲时长',duration,[15,30,60,120,180,300],customDurationLabel,(v)=>setState((){duration=v;scheduleDraft();}),allowInline:true))
      ])),
      const SizedBox(height:8),
      Theme(data:Theme.of(context).copyWith(dividerColor:Colors.transparent),child:ExpansionTile(
        key:const PageStorageKey('custom-credit'),
        tilePadding:const EdgeInsets.symmetric(horizontal:8),childrenPadding:const EdgeInsets.only(bottom:8),
        shape:const Border(),collapsedShape:const Border(),minTileHeight:48,
        iconColor:subtle,collapsedIconColor:subtle,
        leading:Icon(Icons.album_outlined,color:muted,size:20),
        title:Row(children:[
          Expanded(child:Text('作品名称与署名',style:TextStyle(color:heading,fontSize:16,fontWeight:FontWeight.w400))),
          Text('选填',style:TextStyle(color:subtle,fontSize:12))
        ]),
        children:[
          customCard(Column(children:[
            customField(songName,'歌曲名称',lines:1,limit:60,embedded:true,padding:const EdgeInsets.symmetric(vertical:9)),
            customDivider(),
            customField(author,'你的名字',lines:1,limit:60,embedded:true,padding:const EdgeInsets.symmetric(vertical:9))
          ]))
        ])),
      const SizedBox(height:10),
      if(!keyboardOpen)SizedBox(width:double.infinity,height:52,child:FilledButton(
        style:FilledButton.styleFrom(backgroundColor:accent,foregroundColor:Colors.white,
          disabledBackgroundColor:const Color(0xffe6deef),disabledForegroundColor:const Color(0xff9585ad),
          shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))),
        onPressed:currentJob!=null?()=>showTask():taskActive?notifyCreationBusy:!ready?null:startCustom,
        child:Row(mainAxisAlignment:MainAxisAlignment.center,children:[
          _MuseHomeIcon(icon:Icons.auto_awesome_outlined,color:ready||taskActive?Colors.white:const Color(0xff9585ad),size:20),
          const SizedBox(width:7),Text(taskActive?'查看创作进度':'开始创作',style:const TextStyle(fontSize:16,fontWeight:FontWeight.w500))
        ])))
    ]);
  Widget lyricGrid(List<String> values,int columns,String selected,String Function(String) label,ValueChanged<String> choose,{bool white=false})=>
    LayoutBuilder(builder:(c,box)=>Wrap(spacing:8,runSpacing:8,children:[
      for(final v in values)SizedBox(width:(box.maxWidth-8*(columns-1))/columns,child:Material(
        color:v==selected?accent:white?Colors.white:tint,borderRadius:BorderRadius.circular(22),
        child:InkWell(borderRadius:BorderRadius.circular(22),onTap:taskActive?null:(){FocusManager.instance.primaryFocus?.unfocus();if(v!=selected)unawaited(HapticFeedback.selectionClick());choose(v);},
          child:Padding(padding:const EdgeInsets.symmetric(vertical:9,horizontal:3),child:Text(label(v),textAlign:TextAlign.center,maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:14,fontWeight:v==selected?FontWeight.w600:FontWeight.w400,color:v==selected?Colors.white:muted)))))
      )
    ]));
  Widget lyricsPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.fromLTRB(20,12,20,20),children:[
    Row(children:[Expanded(child:Text('AI 写歌词',style:TextStyle(fontSize:27,fontWeight:FontWeight.w600,color:heading))),IconButton(tooltip:'歌词历史',onPressed:showLyricHistory,icon:Icon(Icons.history,color:accent,size:23))]),
    const SizedBox(height:12),
    Container(padding:const EdgeInsets.fromLTRB(16,12,14,12),decoration:BoxDecoration(borderRadius:BorderRadius.circular(18),gradient:const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xffe5d8f5),Color(0xfff1e9fa)])),child:Row(children:[
      Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('把心事，写成诗。',style:TextStyle(fontSize:20,fontWeight:FontWeight.w600,color:heading)),
        const SizedBox(height:9),Text('那些说不出口的话，让歌词替你表达。',style:TextStyle(fontSize:12,height:1.45,color:muted))
      ])),
      const SizedBox(width:5),const SizedBox(width:72,height:76,child:CustomPaint(painter:_LyricPaperArt()))
    ])),
    const SizedBox(height:16),customLabel('你想写什么？'),
    customCard(Column(crossAxisAlignment:CrossAxisAlignment.end,children:[
      customField(lyricTopic,'一个故事、一段回忆、一个人，或者此刻的心情……',lines:5,limit:500,embedded:true,padding:const EdgeInsets.symmetric(vertical:8)),
      ValueListenableBuilder<TextEditingValue>(valueListenable:lyricTopic,builder:(c,v,_)=>Padding(padding:const EdgeInsets.only(bottom:6),child:Text('${v.text.characters.length}/500',style:TextStyle(fontSize:12,color:subtle))))
    ])),
    const SizedBox(height:16),customLabel('歌词风格',trailing:Text('单选',style:TextStyle(color:subtle,fontSize:12))),
    lyricGrid(lyricStyles,3,lyricStyle,lyricStyleLabel,(v)=>setState((){lyricStyle=v;scheduleDraft();})),
    if(lyricStyle=='自定义')...[const SizedBox(height:8),customField(lyricCustom,'输入歌词风格',lines:1)],
    const SizedBox(height:16),customLabel('情感表达'),
    lyricGrid(['自动','温柔','思念','治愈','伤感','热血','快乐','释怀'],4,lyricEmotion,(v)=>v,(v)=>setState((){lyricEmotion=v;scheduleDraft();}),white:true),
    const SizedBox(height:14),
    customCard(Column(children:[
      customOption(Icons.translate,'歌词语言','中文',()=>notify('目前支持中文歌词')),
      customDivider(),
      customOption(Icons.schedule,'歌曲时长',customDurationLabel(lyricDuration),taskActive?null:()=>customSelect<int>('歌曲时长',lyricDuration,[15,30,60,120,180,300],customDurationLabel,(v)=>setState((){lyricDuration=v;scheduleDraft();})))
    ])),
    const SizedBox(height:14),musePrimary(pending!=null?'查看创作进度':'开始写歌词',Icons.draw_outlined,pending!=null?()=>showTask():taskActive?notifyCreationBusy:!ready?null:()=>generateLyrics()),
    ValueListenableBuilder<TextEditingValue>(valueListenable:lyricOutput,builder:(c,v,_)=>v.text.trim().isEmpty?const SizedBox.shrink():Center(child:customInlineAction('查看歌词作品',taskActive?null:showLyricResult)))
  ]);
  Future<void> saveLyricResult()async{
    if(lyricRecordId.isEmpty)lyricRecordId=DateTime.now().toIso8601String();
    final existing=lyricHistory.where((v)=>(v['id']??v['created']).toString()==lyricRecordId).firstOrNull;
    final record=<String,dynamic>{'id':lyricRecordId,'title':lyricTitle,'topic':lyricTopic.text,'style':lyricStyle,'custom':lyricCustom.text,'emotion':lyricEmotion,'duration':lyricDuration,'lyrics':lyricOutput.text,'phase':'succeeded'};
    if(existing==null){record['created']=DateTime.now().toIso8601String();lyricHistory.insert(0,record);}else{existing.addAll(record);}
    await saveDraft();
  }
  Future<void> showLyricResult()async{
    if(lyricResultOpen||lyricOutput.text.trim().isEmpty||!mounted)return;
    lyricResultOpen=true;showLyricTags=false;
    String? next;
    bool openingMusic=false;
    try{
      await Navigator.push<void>(context,MaterialPageRoute(builder:(ctx)=>StatefulBuilder(builder:(c,refresh){
        final content=lyricsForReading(lyricOutput.text,sections:showLyricTags);
        final name=lyricTitle.trim().isNotEmpty?lyricTitle:lyricTopic.text.isEmpty?'我的歌词':shortText(lyricTopic.text,24);
        Future<void> rename()async{
          final v=await editText('歌词作品名称',name);
          if(v!=null&&v.trim().isNotEmpty&&mounted){lyricTitle=shortText(v.trim(),60);await saveLyricResult();if(c.mounted)refresh((){});}
        }
        Future<void> modify()async{
          final v=await editText('修改歌词',lyricOutput.text);
          if(v!=null&&v.trim().isNotEmpty&&mounted){lyricOutput.text=v;await saveLyricResult();if(c.mounted)refresh((){});}
        }
        Future<void> copy()async{await Clipboard.setData(ClipboardData(text:lyricsForReading(lyricOutput.text)));if(mounted)notify('歌词已复制');}
        return Scaffold(backgroundColor:pageBg,appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,
          leading:IconButton(onPressed:()=>Navigator.pop(c),icon:Icon(Icons.arrow_back_ios_new,color:accent,size:19)),
          title:Text('歌词作品',style:TextStyle(color:heading,fontSize:18,fontWeight:FontWeight.w500)),
          actions:[PopupMenuButton<String>(icon:Icon(Icons.more_horiz,color:accent),onSelected:(v){if(v=='rename'){unawaited(rename());}else if(v=='copy'){unawaited(copy());}else if(v=='edit'){unawaited(modify());}},itemBuilder:(c)=>const [
            PopupMenuItem(value:'rename',child:Row(children:[Icon(Icons.drive_file_rename_outline,color:purple,size:19),SizedBox(width:10),Text('修改名称')])),PopupMenuItem(value:'edit',child:Row(children:[Icon(Icons.edit_outlined,color:purple,size:19),SizedBox(width:10),Text('修改歌词')])),PopupMenuItem(value:'copy',child:Row(children:[Icon(Icons.copy_outlined,color:purple,size:19),SizedBox(width:10),Text('复制歌词')]))])]),
          body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(20,14,20,24),children:[
            Center(child:Container(width:52,height:52,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(17)),child:const Icon(Icons.edit_note_rounded,color:purple,size:29))),const SizedBox(height:10),
            Row(mainAxisAlignment:MainAxisAlignment.center,children:[
              Flexible(child:Text(name,textAlign:TextAlign.center,style:TextStyle(fontSize:26,height:1.25,fontWeight:FontWeight.w600,color:heading))),
              IconButton(tooltip:'修改名称',onPressed:rename,icon:Icon(Icons.edit_outlined,size:16,color:subtle))
            ]),
            Text(lyricStyleLabel(lyricStyle)+' · '+lyricEmotion,textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:14)),
            const SizedBox(height:20),customLabel('歌词正文',trailing:customInlineAction(showLyricTags?'隐藏歌曲段落':'显示歌曲段落',()=>refresh(()=>showLyricTags=!showLyricTags))),
            customCard(SizedBox(width:double.infinity,child:Padding(padding:const EdgeInsets.symmetric(horizontal:8,vertical:12),child:SelectableText(content,textAlign:TextAlign.center,style:TextStyle(fontSize:16,height:1.95,letterSpacing:.15,color:heading))))),
            const SizedBox(height:12),Row(children:[
              Expanded(child:museActionCard('修改歌词',Icons.edit_outlined,taskActive?null:modify)),
              const SizedBox(width:8),Expanded(child:museActionCard('重新写一版',Icons.refresh,taskActive?notifyCreationBusy:(){next='again';Navigator.pop(c);})),
              const SizedBox(width:8),Expanded(child:museActionCard('复制歌词',Icons.copy_outlined,copy))
            ]),
            const SizedBox(height:12),
            Material(color:accent,borderRadius:BorderRadius.circular(18),child:InkWell(borderRadius:BorderRadius.circular(18),onTap:taskActive?notifyCreationBusy:()async{if(openingMusic)return;openingMusic=true;try{await useLyrics(onAccepted:(){if(c.mounted)Navigator.pop(c);});}finally{openingMusic=false;}},child:Padding(padding:const EdgeInsets.symmetric(vertical:16,horizontal:8),child:Column(children:[
              const Row(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(Icons.music_note_outlined,color:Colors.white,size:21),SizedBox(width:5),Text('把它变成一首歌',style:TextStyle(color:Colors.white,fontSize:17,fontWeight:FontWeight.w500))]),
              const SizedBox(height:6),Text('为这段文字配上旋律',textAlign:TextAlign.center,style:TextStyle(color:Colors.white.withValues(alpha:.8),fontSize:12,height:1.4))
            ])))),
            const SizedBox(height:14),if(prefs!=null&&lyricRecordId.isNotEmpty)savedNote('歌词已自动保存')
          ])));
      })));
    }finally{lyricResultOpen=false;}
    if(!mounted)return;
    if(next=='again'){final prior=lyricHistory.where((v)=>historyId(v)==lyricRecordId).firstOrNull;await generateLyrics(historyRetry:prior);}
  }
  Future<String?> editText(String label,String initial)async{
    var value=initial;
    return showDialog<String>(context:context,builder:(c)=>AlertDialog(title:Text(label),content:TextFormField(initialValue:initial,maxLines:8,onChanged:(v)=>value=v,style:TextStyle(color:heading,fontSize:15,height:1.7),decoration:editorDecoration('在这里修改内容')),actions:[TextButton(onPressed:()=>Navigator.pop(c),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(c,value),child:const Text('保存'))]));
  }
  String workDuration(Map<String,dynamic> w){final n=w['duration'];return n is num&&n.isFinite&&n>=0?clock(Duration(seconds:n.round())):'—';}
  bool isInstrumentalWork(Map<String,dynamic> w){final t=(w['lyrics']??'').toString().trim().toLowerCase();return t.isEmpty||t=='[instrumental]'||t=='[inst]';}
  Future<void> versionAction(Map<String,dynamic> w,String type,{VoidCallback? onAccepted})async{
    if(taskActive){notifyCreationBusy();return;}
    final old=w['draft'];
    if(old is! Map){notify('这首旧作品缺少原来的创作内容，无法直接再次创作');return;}
    final yes=await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('创作新的版本'),content:const Text('将沿用这首歌的创作内容，替换当前草稿。原作品仍会保留。'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(c,true),child:const Text('继续'))]));
    if(yes!=true||!mounted||taskActive)return;
    onAccepted?.call();
    setState((){applyDraft(Map<String,dynamic>.from(old));creationGroup=workGroup(w);songName.text=w['name'].toString();tab=0;customCreation=true;});
    await saveDraft();
    if(!mounted||taskActive)return;
    if(type=='lyrics'){await editLyrics();return;}
    if(type=='voice'){
      final value=await showModalBottomSheet<String>(context:context,isScrollControlled:true,builder:(c)=>SafeArea(child:ListView(shrinkWrap:true,padding:const EdgeInsets.fromLTRB(20,0,20,12),children:[
        sheetHeading('换个声音'),for(final v in ['自动','男声','女声','男女合唱','纯音乐'])sheetChoice(v,v==(instrumental?'纯音乐':voice),()=>Navigator.pop(c,v),icon:Icons.mic_none)
      ])));
      if(value!=null&&mounted){setState((){instrumental=value=='纯音乐';if(!instrumental)voice=value;});await saveDraft();}
    }else if(type=='style'){
      final value=await showModalBottomSheet<String>(context:context,isScrollControlled:true,builder:(c)=>SafeArea(child:ListView(shrinkWrap:true,padding:const EdgeInsets.fromLTRB(20,0,20,12),children:[
        sheetHeading('换种风格'),for(final v in styles.where((v)=>v!='自定义'))sheetChoice(v,v==style,()=>Navigator.pop(c,v),icon:Icons.music_note_outlined)
      ])));
      if(value!=null&&mounted){setState((){templateMode=false;style=value;});await saveDraft();}
    }else if(type=='again'){await generate();}
  }
  Widget musicBadge({double size=44})=>Container(width:size,height:size,alignment:Alignment.center,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(12)),child:_MuseHomeIcon(icon:Icons.music_note_outlined,color:accent,size:22));
  Widget versionPlay(Map<String,dynamic> w)=>StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>IconButton(
    padding:EdgeInsets.zero,constraints:const BoxConstraints(minWidth:40,minHeight:44),onPressed:()=>play(w),
    icon:Icon(playing==w['file']&&s.data?.playing==true&&s.data?.processingState!=ProcessingState.completed?Icons.pause_circle:Icons.play_circle,color:accent,size:24)));
  Widget workMenu(Map<String,dynamic> w,{bool inDetail=false,ValueChanged<String>? onAction})=>Builder(builder:(anchor)=>IconButton(
    tooltip:'作品操作',padding:EdgeInsets.zero,icon:Icon(Icons.more_vert,color:subtle,size:20),onPressed:()async{
      final selected=await showModalBottomSheet<String>(context:anchor,isScrollControlled:true,backgroundColor:pageBg,showDragHandle:true,shape:const RoundedRectangleBorder(borderRadius:BorderRadius.vertical(top:Radius.circular(24))),builder:(c)=>SafeArea(child:ListView(shrinkWrap:true,padding:const EdgeInsets.fromLTRB(20,0,20,18),children:[
        sheetHeading('作品操作'),
        customCard(Column(children:[
          for(final item in [if(!inDetail)('versions','作品详情',Icons.library_music_outlined),('detail','播放与歌词',Icons.play_circle_outline),('recreate','再次创作',Icons.refresh),('share_video','分享作品',Icons.share_outlined),('export','导出作品',Icons.download_outlined),('author','修改署名',Icons.person_outline),('cover','更换封面',Icons.image_outlined),('lyrics','导出歌词',Icons.description_outlined),('rename','重命名',Icons.edit_outlined)])
            InkWell(borderRadius:BorderRadius.circular(12),onTap:()=>Navigator.pop(c,item.$1),child:Padding(padding:const EdgeInsets.symmetric(vertical:9),child:Row(children:[Container(width:32,height:32,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(10)),child:Icon(item.$3,color:accent,size:18)),const SizedBox(width:12),Expanded(child:Text(item.$2,style:TextStyle(color:heading,fontSize:15)))])))
        ])),const SizedBox(height:9),
        customCard(InkWell(onTap:()=>Navigator.pop(c,'delete'),child:Padding(padding:const EdgeInsets.symmetric(vertical:8),child:Row(children:[const Icon(Icons.delete_outline,color:Color(0xffb65e72),size:20),const SizedBox(width:12),const Text('删除作品',style:TextStyle(color:Color(0xffb65e72),fontSize:15))])))),
        TextButton(onPressed:()=>Navigator.pop(c),child:const Text('取消'))
      ])));
      if(selected==null||!mounted)return;
      if(onAction!=null){onAction(selected);return;}
      if(selected=='versions'){unawaited(workDetails(w));}else{unawaited(action(selected,w,context));}
    }));
  String workStyleLabel(Map<String,dynamic> w){
    final d=w['draft'];
    if(d is! Map)return '原始版本';
    final v=(d['template_name']??d['style']??'自动').toString();
    return v=='自动'?'自由风格':v=='自定义'?(d['custom']??v).toString():displayStyle(v);
  }
  Future<void> workDetails(Map<String,dynamic> w)async{
    String? selected;var chosen=w;
    final versions=works.where((v)=>workGroup(v)==workGroup(w)).toList();
    if(versions.isEmpty)return;
    final oldest=versions.last;
    bool operating=false;
    Future<void> detailAction(BuildContext c,VoidCallback refresh,String a,Map<String,dynamic> item)async{
      if(operating||!c.mounted)return;
      if(a=='recreate'){
        if(taskActive){notifyCreationBusy();return;}
        if(item['draft'] is! Map){notify('这首旧作品缺少原来的创作内容');return;}
        selected=a;chosen=item;Navigator.pop(c);return;
      }
      operating=true;
      try{await action(a,item,context);if(!c.mounted)return;
        versions.removeWhere((v)=>!works.contains(v));
        if(versions.isEmpty){Navigator.pop(c);return;}
        if(!versions.contains(chosen))chosen=versions.first;
        refresh();
      }finally{operating=false;}
    }
    await Navigator.push<void>(context,MaterialPageRoute(builder:(route)=>StatefulBuilder(builder:(c,refresh)=>Scaffold(
      backgroundColor:pageBg,
      appBar:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,centerTitle:true,title:Text('作品详情',style:TextStyle(color:heading,fontSize:18,fontWeight:FontWeight.w500)),leading:IconButton(onPressed:()=>Navigator.pop(c),icon:Icon(Icons.arrow_back_ios_new,color:accent,size:19)),actions:[
        workMenu(chosen,inDetail:true,onAction:(a)=>unawaited(detailAction(c,()=>refresh((){}),a,chosen)))
      ]),
      body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(20,14,20,24),children:[
        Center(child:LayoutBuilder(builder:(c,box)=>GestureDetector(onTap:()async{await changeCover(chosen);if(c.mounted)refresh((){});},child:Container(width:math.min(box.maxWidth*.80,290.0),height:math.min(box.maxWidth*.80,290.0),decoration:BoxDecoration(borderRadius:BorderRadius.circular(16),boxShadow:[BoxShadow(color:heading.withValues(alpha:.10),blurRadius:16,offset:const Offset(0,6))]),child:workCover(chosen))))),
        const SizedBox(height:20),
        Text(chosen['name'].toString(),textAlign:TextAlign.center,style:TextStyle(fontSize:26,height:1.25,fontWeight:FontWeight.w600,color:heading)),
        const SizedBox(height:7),Text('我的音乐作品 · ${versions.length} 种演绎',textAlign:TextAlign.center,style:TextStyle(color:muted,fontSize:14)),
        const SizedBox(height:20),
        customCard(Column(children:[
          for(final item in versions)...[
            if(item!=versions.first)customDivider(),
            Padding(padding:const EdgeInsets.symmetric(vertical:12),child:Row(children:[
              musicBadge(),const SizedBox(width:9),
              Expanded(child:InkWell(onTap:()=>refresh(()=>chosen=item),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
                Text(workVersion(item),style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500),maxLines:2,overflow:TextOverflow.ellipsis),
                const SizedBox(height:5),Text(workDuration(item)+(identical(item,oldest)?' · 初次创作':''),style:TextStyle(color:muted,fontSize:12))
              ]))),
              versionPlay(item),
              workMenu(item,inDetail:true,onAction:(a)=>unawaited(detailAction(c,()=>refresh((){}),a,item)))
            ]))
          ]
        ])),
        const SizedBox(height:16),Text('换一种感觉，重新演绎',style:TextStyle(fontSize:17,fontWeight:FontWeight.w500,color:heading)),const SizedBox(height:12),
        for(final pair in [[('换个声音','voice',Icons.mic_none),('换种风格','style',Icons.music_note_outlined)],[('修改歌词','edit_lyrics',Icons.edit_note_rounded),('再生成一版','again',Icons.refresh)]])...[
          Row(children:[for(var i=0;i<pair.length;i++)...[
            if(i>0)const SizedBox(width:8),
            Expanded(child:SizedBox(height:47,child:TextButton.icon(style:TextButton.styleFrom(backgroundColor:Colors.white,foregroundColor:heading,side:const BorderSide(color:Color(0xffeee9f4),width:.65),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(15))),onPressed:taskActive?notifyCreationBusy:chosen['draft'] is! Map?null:()async{if(operating)return;operating=true;try{await versionAction(chosen,pair[i].$2=='edit_lyrics'?'lyrics':pair[i].$2,onAccepted:(){if(c.mounted)Navigator.pop(c);});}finally{operating=false;}},icon:Icon(pair[i].$3,color:accent,size:18),label:Text(pair[i].$1,style:const TextStyle(fontSize:14)))))
          ]]),const SizedBox(height:8)
        ],
        Row(children:[Expanded(child:musePrimary('分享作品',Icons.share_outlined,()=>unawaited(detailAction(c,()=>refresh((){}),'share_video',chosen)))),const SizedBox(width:8),Expanded(child:SizedBox(height:54,child:TextButton.icon(style:TextButton.styleFrom(backgroundColor:Colors.white,foregroundColor:accent,side:const BorderSide(color:Color(0xffe4d9f0)),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18))),onPressed:()=>unawaited(detailAction(c,()=>refresh((){}),'export',chosen)),icon:const Icon(Icons.download_outlined,size:19),label:const Text('导出歌曲',style:TextStyle(fontSize:16)))))]),
      ]))
    ))));
    if(!mounted||selected==null)return;
    if(['voice','style','edit_lyrics','again'].contains(selected)){await versionAction(chosen,selected=='edit_lyrics'?'lyrics':selected!);}
    else{await action(selected!,chosen,context);}
  }
  Widget workRow(Map<String,dynamic> w,{int versions=1})=>Row(children:[
    InkWell(onTap:()=>workDetails(w),child:SizedBox(width:72,height:72,child:workCover(w,compact:true))),
    const SizedBox(width:10),Expanded(child:InkWell(onTap:()=>workDetails(w),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Text(w['name'].toString(),maxLines:2,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:16,height:1.3,fontWeight:FontWeight.w600,color:heading)),
      const SizedBox(height:6),Text(workStyleLabel(w)+' · '+workDuration(w),maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(fontSize:13,color:muted)),
      if(versions>1)...[const SizedBox(height:6),Row(children:[Icon(Icons.layers_outlined,color:accent,size:15),const SizedBox(width:5),Text('$versions 个版本',style:TextStyle(color:accent,fontSize:12))])]
    ]))),
    versionPlay(w),workMenu(w)
  ]);
  Widget worksPage(){
    final groups=groupedWorks(works,search.text);
    return ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
      Row(children:[Expanded(child:Text('我的作品',style:TextStyle(fontSize:27,fontWeight:FontWeight.w700,color:heading))),Text(groups.length==groupedWorks(works,'').length?'${groups.length} 首音乐':'${groupedWorks(works,'').length} 首音乐',style:TextStyle(color:muted,fontSize:14))]),
      const SizedBox(height:12),Text('每一首歌，都记录着你的灵感。',style:TextStyle(color:subtle,fontSize:14)),const SizedBox(height:14),
      TextField(controller:search,textInputAction:TextInputAction.search,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),decoration:InputDecoration(isDense:true,contentPadding:const EdgeInsets.symmetric(vertical:12,horizontal:10),prefixIcon:Icon(Icons.search,color:subtle,size:20),hintText:'寻找你的作品',hintStyle:TextStyle(color:subtle,fontSize:14),suffixIcon:search.text.isEmpty?null:IconButton(onPressed:search.clear,icon:const Icon(Icons.close)))),
      const SizedBox(height:12),
      if(works.isEmpty)panel(Padding(padding:const EdgeInsets.symmetric(vertical:24),child:Column(children:[Container(width:62,height:62,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(20)),child:Icon(Icons.library_music_outlined,size:32,color:accent)),const SizedBox(height:12),Text('还没有作品',style:TextStyle(color:heading,fontSize:17,fontWeight:FontWeight.w600)),const SizedBox(height:6),Text('第一段旋律，从这里开始。',style:TextStyle(color:muted,fontSize:13)),TextButton(onPressed:()=>setState((){tab=0;customCreation=false;}),child:const Text('创作第一首音乐'))]))),
      if(works.isNotEmpty&&groups.isEmpty)panel(Padding(padding:const EdgeInsets.symmetric(vertical:22),child:Column(children:[Icon(Icons.search,color:subtle,size:34),const SizedBox(height:10),Text('没有找到这首作品',style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500)),const SizedBox(height:6),Text('换个关键词，再找找看。',style:TextStyle(color:muted,fontSize:13))]))),
      for(final group in groups)Padding(padding:const EdgeInsets.only(bottom:12),child:customCard(workRow(group.first,versions:group.length),padding:const EdgeInsets.symmetric(horizontal:12,vertical:13)))
    ]);
  }
  Widget miniPlayer(){
    final w=works.where((w)=>w['file']==playing).firstOrNull;
    if(w==null)return const SizedBox.shrink();
    return Padding(padding:const EdgeInsets.fromLTRB(20,4,20,5),child:customCard(Row(children:[
      Expanded(child:InkWell(onTap:()=>showPlayer(w),child:Row(children:[
        musicBadge(size:40),const SizedBox(width:9),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(w['name'].toString(),maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:heading,fontSize:15,fontWeight:FontWeight.w500)),
          const SizedBox(height:4),StreamBuilder<PlayerState>(stream:player.playerStateStream,builder:(c,s)=>Text(s.data?.playing==true&&s.data?.processingState!=ProcessingState.completed?'正在播放':'已暂停',style:TextStyle(color:muted,fontSize:12)))
        ]))
      ]))),versionPlay(w),IconButton(tooltip:'下一首',onPressed:player.hasNext?()=>skip(true):null,icon:Icon(Icons.skip_next_outlined,color:accent,size:22))
    ]),padding:const EdgeInsets.symmetric(horizontal:12,vertical:9)));
  }
  Widget settingsPage()=>ListView(keyboardDismissBehavior:ScrollViewKeyboardDismissBehavior.onDrag,padding:const EdgeInsets.all(20),children:[
    Text('设置',style:TextStyle(fontSize:27,fontWeight:FontWeight.w600,color:heading)),
    const SizedBox(height:22),
    Text('创作服务连接',style:TextStyle(fontSize:13,fontWeight:FontWeight.w600,color:muted)),
    const SizedBox(height:8),
    panel(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[
        Container(width:42,height:42,decoration:BoxDecoration(color:tint,borderRadius:BorderRadius.circular(13)),child:Icon(Icons.dns_outlined,color:accent)),
        const SizedBox(width:12),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('创作服务连接',style:TextStyle(color:heading,fontSize:16,fontWeight:FontWeight.w600)),
          const SizedBox(height:4),
          Row(children:[
            Container(width:8,height:8,decoration:BoxDecoration(shape:BoxShape.circle,color:connectionState=='connected'?const Color(0xff329568):connectionState=='error'?Colors.red:connectionState=='checking'?Colors.orange:subtle)),
            const SizedBox(width:6),
            Expanded(child:Text(connectionState=='connected'?'已连接 · $connectedRoute':connectionState=='error'?'连接失败':connectionState=='checking'?'正在连接':'未检测',style:TextStyle(fontSize:12,color:muted)))
          ])
        ])),
        IconButton(tooltip:'刷新连接状态',onPressed:probing||checking?null:()=>refreshConnection(),icon:Icon(Icons.refresh,color:accent))
      ]),
      const SizedBox(height:12),customDivider(),const SizedBox(height:12),
      TextField(controller:address,onChanged:connectionEdited,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!taskActive&&!checking,keyboardType:TextInputType.url,autocorrect:false,
        decoration:const InputDecoration(labelText:'内网地址',hintText:'http://192.168.1.108:8001',prefixIcon:Icon(Icons.wifi))),
      const SizedBox(height:9),customDivider(),const SizedBox(height:9),
      TextField(controller:remoteAddress,onChanged:connectionEdited,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!taskActive&&!checking,keyboardType:TextInputType.url,autocorrect:false,
        decoration:const InputDecoration(labelText:'外网地址',hintText:'https://39.174.168.96:8443',prefixIcon:Icon(Icons.public))),
      const SizedBox(height:9),customDivider(),const SizedBox(height:9),
      TextField(controller:token,onChanged:connectionEdited,onTapOutside:(_)=>FocusManager.instance.primaryFocus?.unfocus(),textInputAction:TextInputAction.done,
        enabled:!taskActive&&!checking,obscureText:true,autocorrect:false,enableSuggestions:false,
        decoration:const InputDecoration(labelText:'连接密钥',prefixIcon:Icon(Icons.key_outlined))),
      const SizedBox(height:12),
      SizedBox(width:double.infinity,child:FilledButton(onPressed:taskActive||checking||probing?null:check,child:Text(checking?'连接中…':'连接并保存'))),
      if(connection.isNotEmpty)Padding(padding:const EdgeInsets.only(top:8),child:Text(connection,style:TextStyle(color:muted,fontSize:12))),
    ])),
    const SizedBox(height:20),
    Text('高级设置（管理员）',style:TextStyle(fontSize:13,fontWeight:FontWeight.w600,color:muted)),
    const SizedBox(height:8),
    panel(Column(children:[
      ListTile(contentPadding:EdgeInsets.zero,leading:const Icon(Icons.tune_rounded,color:purple),
        title:const Text('引擎管理',style:TextStyle(fontWeight:FontWeight.w600)),
        subtitle:const Text('管理员专用 · 调整电脑端创作引擎'),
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
    Text('MUSE 会自动选择可用的连接方式。仅使用内网地址时，请连接可信的 Wi-Fi。',style:TextStyle(color:subtle,fontSize:12,height:1.5)),
    const SizedBox(height:20),
    Center(child:Text('MUSE · 开发测试版',style:TextStyle(color:subtle,fontSize:12))),
  ]);
  @override Widget build(BuildContext context)=>PopScope(canPop:!showingSettings&&!(tab==0&&customCreation),onPopInvokedWithResult:(didPop,_){if(didPop)return;if(showingSettings){closeSettings();}else if(tab==0&&customCreation){closeCustomCreation();}},child:Scaffold(
    appBar:!showingSettings&&(tab!=0||customCreation)?null:AppBar(backgroundColor:pageBg,surfaceTintColor:Colors.transparent,toolbarHeight:54,titleSpacing:showingSettings?null:20,leading:showingSettings?IconButton(tooltip:'返回',onPressed:closeSettings,icon:const Icon(Icons.arrow_back_ios_new)):null,title:Row(children:[Container(width:36,height:36,decoration:BoxDecoration(color:purple,borderRadius:BorderRadius.circular(10)),child:Icon(Icons.graphic_eq,color:Colors.white,size:22)),SizedBox(width:9),Text('MUSE',style:TextStyle(fontSize:25,fontWeight:FontWeight.w700,color:heading))]),
      actions:[if(keyboardOpen)IconButton(tooltip:'收起键盘',onPressed:()=>FocusManager.instance.primaryFocus?.unfocus(),icon:Icon(Icons.keyboard_hide_outlined,color:accent)),if(developmentSettings&&!showingSettings)Padding(padding:const EdgeInsets.only(right:6),child:IconButton(tooltip:'设置',onPressed:openSettings,icon:Icon(Icons.settings_outlined,color:accent,size:22)))]),
    body:SafeArea(child:GestureDetector(behavior:HitTestBehavior.translucent,onTap:()=>FocusManager.instance.primaryFocus?.unfocus(),child:Column(children:[
      Expanded(child:showingSettings?settingsPage():IndexedStack(index:tab,children:[createPage(),worksPage(),lyricsPage()])),
      if(!showingSettings&&tab==1&&!keyboardOpen&&playing!=null)miniPlayer()
    ]))),
    bottomNavigationBar:keyboardOpen||showingSettings||(tab==0&&customCreation)?null:SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(20,3,20,5),
      child:ClipRRect(borderRadius:BorderRadius.circular(23),child:BackdropFilter(filter:ui.ImageFilter.blur(sigmaX:18,sigmaY:18),child:Material(color:Colors.white.withValues(alpha:.78),borderRadius:BorderRadius.circular(23),elevation:0,
        child:Row(children:[
          for(final entry in [(Icons.auto_awesome_outlined,'创作'),(Icons.music_note_outlined,'作品'),(Icons.edit_note_rounded,'AI 写歌词')].asMap().entries)
            Expanded(child:Semantics(button:true,selected:tab==entry.key,child:InkWell(
              borderRadius:BorderRadius.circular(20),onTap:(){ FocusManager.instance.primaryFocus?.unfocus(); setState(()=>tab=entry.key); },
              child:Padding(padding:const EdgeInsets.symmetric(vertical:9),child:Column(mainAxisSize:MainAxisSize.min,children:[
                _MuseHomeIcon(icon:entry.value.$1,size:21,color:tab==entry.key?accent:subtle),
                SizedBox(height:4),Text(entry.value.$2,style:TextStyle(fontSize:12,fontWeight:FontWeight.w400,color:tab==entry.key?accent:subtle))
              ])))))
        ])))))))); 
  @override void dispose(){ _museNavigation.onReturnHome=null;WidgetsBinding.instance.removeObserver(this); connectionTimer?.cancel(); remoteAddress.dispose(); draftTimer?.cancel(); author.dispose();lyricTopic.dispose();lyricCustom.dispose();lyricOutput.dispose(); indexSub?.cancel(); durationSaveSub?.cancel(); currentTrack.dispose(); player.dispose(); search.dispose(); adminKey.dispose(); songName.dispose(); idea.dispose();themeTopic.dispose(); prompt.dispose();lyrics.dispose();custom.dispose();address.dispose();token.dispose();super.dispose(); }
}

class MuseWave extends StatefulWidget {
  final Color color;
  const MuseWave({super.key,this.color=purple});
  @override State<MuseWave> createState()=>_MuseWaveState();
}
class _MuseWaveState extends State<MuseWave> with SingleTickerProviderStateMixin {
  late final AnimationController anim=AnimationController(vsync:this,duration:const Duration(milliseconds:1500))..repeat();
  @override Widget build(BuildContext context)=>AnimatedBuilder(animation:anim,builder:(c,_)=>SizedBox(height:34,child:Row(mainAxisSize:MainAxisSize.min,children:List.generate(9,(i)=>Container(width:4,height:8+24*(0.5+0.5*math.sin(anim.value*math.pi*2+i*0.75)),margin:const EdgeInsets.symmetric(horizontal:2),decoration:BoxDecoration(color:widget.color.withValues(alpha:0.65+0.035*i),borderRadius:BorderRadius.circular(5)))))));
  @override void dispose(){anim.dispose();super.dispose();}
}

// Consistent thin, rounded outlines for the approved home and tab artwork.
class _MuseHomeIcon extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  const _MuseHomeIcon({required this.icon,required this.color,this.size=22});
  @override Widget build(BuildContext context) {
    if(icon!=Icons.nightlight_round && icon!=Icons.location_city_outlined &&
       icon!=Icons.music_note_outlined && icon!=Icons.favorite_border &&
       icon!=Icons.auto_awesome_outlined && icon!=Icons.edit_note_rounded) {
      return Icon(icon,color:color,size:size);
    }
    return SizedBox.square(dimension:size,child:CustomPaint(painter:_MuseHomeIconPainter(icon,color)));
  }
}
class _MuseHomeIconPainter extends CustomPainter {
  final IconData icon;
  final Color color;
  const _MuseHomeIconPainter(this.icon,this.color);
  @override void paint(Canvas canvas,Size size) {
    canvas.save();
    canvas.scale(size.width/24,size.height/24);
    final p=Paint()..color=color..style=PaintingStyle.stroke..strokeWidth=1.7
      ..strokeCap=StrokeCap.round..strokeJoin=StrokeJoin.round;
    if(icon==Icons.nightlight_round) {
      canvas.drawPath(Path()..moveTo(13,3)..cubicTo(5,2,1,11,5,17)
        ..cubicTo(9,23,17,22,21,16)..cubicTo(12,18,7,10,13,3)..close(),p);
    } else if(icon==Icons.location_city_outlined) {
      canvas.drawPath(Path()..moveTo(2,21)..lineTo(22,21)
        ..moveTo(4,21)..lineTo(4,5)..quadraticBezierTo(4,3,6,3)
        ..lineTo(11,3)..quadraticBezierTo(13,3,13,5)..lineTo(13,21)
        ..moveTo(13,9)..lineTo(18,9)..quadraticBezierTo(20,9,20,11)..lineTo(20,21)
        ..moveTo(8,21)..lineTo(8,16)..lineTo(10,16)..lineTo(10,21),p);
    } else if(icon==Icons.music_note_outlined) {
      canvas.drawOval(const Rect.fromLTWH(4,15,7,6),p);
      canvas.drawPath(Path()..moveTo(11,18)..lineTo(11,3)..quadraticBezierTo(15,6,20,7),p);
    } else if(icon==Icons.favorite_border) {
      canvas.drawPath(Path()..moveTo(12,21)..cubicTo(8,17,2,13,2,8)
        ..cubicTo(2,2,9,2,12,7)..cubicTo(15,2,22,2,22,8)
        ..cubicTo(22,13,16,17,12,21)..close(),p);
    } else if(icon==Icons.auto_awesome_outlined) {
      canvas.drawPath(Path()..moveTo(10,3)..quadraticBezierTo(11,9,18,11)
        ..quadraticBezierTo(11,12,10,20)..quadraticBezierTo(8,12,2,11)
        ..quadraticBezierTo(8,9,10,3)..close(),p);
      canvas.drawCircle(const Offset(20,4),1.8,p);
    } else {
      canvas.drawPath(Path()..moveTo(17,12)..lineTo(17,19)..quadraticBezierTo(17,21,15,21)
        ..lineTo(5,21)..quadraticBezierTo(3,21,3,19)..lineTo(3,8)
        ..quadraticBezierTo(3,6,5,6)..lineTo(11,6),p);
      canvas.drawPath(Path()..moveTo(8,16)..lineTo(9,12)..lineTo(18,3)
        ..quadraticBezierTo(19,2,21,4)..quadraticBezierTo(22,5,21,6)
        ..lineTo(12,15)..close(),p);
    }
    canvas.restore();
  }
  @override bool shouldRepaint(covariant _MuseHomeIconPainter oldDelegate) =>
    oldDelegate.icon!=icon || oldDelegate.color!=color;
}

class _MuseBanner extends StatelessWidget{
  const _MuseBanner();
  @override Widget build(BuildContext context)=>ClipRRect(borderRadius:BorderRadius.circular(22),child:AspectRatio(aspectRatio:2.36,child:Stack(fit:StackFit.expand,children:[
    const CustomPaint(painter:_BannerArt()),
    Align(alignment:Alignment.centerLeft,child:Padding(padding:const EdgeInsets.symmetric(horizontal:18),child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('MUSE STUDIO',style:TextStyle(color:Color(0xffdcc4ff),fontSize:10,letterSpacing:2.6,fontWeight:FontWeight.w400)),
      const SizedBox(height:8),
      const Text('让灵感成为音乐',style:TextStyle(color:Colors.white,fontSize:20,fontWeight:FontWeight.w500)),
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
      final y=h*(.52+i*.034);
      final path=Path()..moveTo(-10,y)..cubicTo(w*.28,y-h*.6,w*.48,y+h*.35,w*.65,y-h*.05)..cubicTo(w*.82,y-h*.5,w*.94,y+h*.2,w+10,y-h*.18);
      canvas.drawPath(path,Paint()..color=const Color(0xffd8b9ff).withValues(alpha:.13)..style=PaintingStyle.stroke..strokeWidth=.8);
    }
    final center=Offset(w*.8,h*.49),r=h*.395;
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
  @override Widget build(BuildContext context)=>AnimatedBuilder(animation:animation,builder:(c,_)=>CustomPaint(painter:_CreationPulseArt(animation.value)));
  @override void dispose(){animation.dispose();super.dispose();}
}

class _CreationPulseArt extends CustomPainter{
  final double phase;
  const _CreationPulseArt(this.phase);
  @override void paint(Canvas canvas,Size size){
    final center=size.center(Offset.zero),r=math.min(size.width,size.height)*.30;
    for(var i=1;i<=3;i++){
      final breathing=math.sin(phase*2*math.pi-i*.65)*2;
      canvas.drawCircle(center,r+i*13+breathing,Paint()..color=purple.withValues(alpha:.29-i*.05)..style=PaintingStyle.stroke..strokeWidth=.9);
    }
    canvas.drawCircle(center,r,Paint()..shader=const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xffa17ae1),Color(0xff6433ab),Color(0xff542b97)]).createShader(Rect.fromCircle(center:center,radius:r)));
    canvas.drawCircle(center,r-7,Paint()..color=Colors.white.withValues(alpha:.16)..style=PaintingStyle.stroke..strokeWidth=1);
    final p=Paint()..color=Colors.white..strokeCap=StrokeCap.round..strokeWidth=4;
    for(var i=0;i<7;i++){
      final length=20+16*(.5+.5*math.sin(phase*2*math.pi+i*.8));
      final x=center.dx+(i-3)*9;
      canvas.drawLine(Offset(x,center.dy-length/2),Offset(x,center.dy+length/2),p);
    }
    final spark=Paint()..color=purple.withValues(alpha:.42)..strokeCap=StrokeCap.round..strokeWidth=1.3;
    for(final o in [const Offset(-.93,-.68),const Offset(.88,-.54),const Offset(-.78,.73),const Offset(.76,.79)]){
      final q=center+o*(r+35);
      canvas.drawLine(q-const Offset(4,0),q+const Offset(4,0),spark);
      canvas.drawLine(q-const Offset(0,4),q+const Offset(0,4),spark);
    }
  }
  @override bool shouldRepaint(covariant _CreationPulseArt oldDelegate)=>phase!=oldDelegate.phase;
}

class _LyricPaperArt extends CustomPainter{
  const _LyricPaperArt();
  @override void paint(Canvas canvas,Size size){
    final w=size.width,h=size.height;
    canvas.drawCircle(Offset(w*.53,h*.51),w*.44,Paint()..color=const Color(0xffd9c6ef));
    canvas.save();canvas.translate(w*.47,h*.49);canvas.rotate(.17);
    final page=Rect.fromCenter(center:Offset.zero,width:w*.57,height:h*.79);
    canvas.drawRRect(RRect.fromRectAndRadius(page,const Radius.circular(5)),Paint()..color=const Color(0xfffffcff));
    final line=Paint()..color=const Color(0xffc6b0e2)..strokeWidth=1.4..strokeCap=StrokeCap.round;
    for(var i=0;i<5;i++){final y=page.top+12+i*7;canvas.drawLine(Offset(page.left+8,y),Offset(page.right-8-i%2*5,y),line);}
    canvas.restore();
    canvas.drawPath(Path()..moveTo(w*.36,h*.75)..lineTo(w*.44,h*.58)..lineTo(w*.83,h*.25)..lineTo(w*.91,h*.35)..lineTo(w*.52,h*.69)..close(),Paint()..color=const Color(0xff976acb));
    canvas.drawPath(Path()..moveTo(w*.36,h*.75)..lineTo(w*.44,h*.58)..lineTo(w*.52,h*.69)..close(),Paint()..color=const Color(0xff6841a2));
  }
  @override bool shouldRepaint(covariant _LyricPaperArt old)=>false;
}
class _VinylRecord extends StatefulWidget{
  final bool spinning;final Widget cover;
  const _VinylRecord({super.key,required this.spinning,required this.cover});
  @override State<_VinylRecord> createState()=>_VinylRecordState();
}
class _VinylRecordState extends State<_VinylRecord> with SingleTickerProviderStateMixin{
  late final AnimationController turn=AnimationController(vsync:this,duration:const Duration(seconds:26));
  @override void initState(){super.initState();if(widget.spinning)turn.repeat();}
  @override void didUpdateWidget(covariant _VinylRecord old){super.didUpdateWidget(old);if(widget.spinning!=old.spinning){if(widget.spinning){turn.repeat();}else{turn.stop();}}}
  @override Widget build(BuildContext context)=>RotationTransition(turns:turn,child:Stack(fit:StackFit.expand,alignment:Alignment.center,children:[
    const CustomPaint(painter:_VinylArt()),
    Center(child:FractionallySizedBox(widthFactor:.30,heightFactor:.30,child:ClipOval(child:widget.cover))),
    const Center(child:CircleAvatar(radius:4,backgroundColor:Colors.white))
  ]));
  @override void dispose(){turn.dispose();super.dispose();}
}
class _VinylArt extends CustomPainter{
  const _VinylArt();
  @override void paint(Canvas canvas,Size size){
    final c=size.center(Offset.zero),r=size.shortestSide/2;
    canvas.drawCircle(c,r,Paint()..color=const Color(0xffece4f5));
    canvas.drawCircle(c,r*.93,Paint()..shader=const RadialGradient(colors:[Color(0xff2d2147),Color(0xff514066)]).createShader(Rect.fromCircle(center:c,radius:r)));
    final p=Paint()..color=const Color(0xff9a81b7).withValues(alpha:.17)..style=PaintingStyle.stroke..strokeWidth=.85;
    for(var i=9;i<=30;i++){canvas.drawCircle(c,r*.91*i/30,p);}
  }
  @override bool shouldRepaint(covariant _VinylArt old)=>false;
}
class _WorkCover extends StatelessWidget{
  final String name,author;
  final bool compact,showTitle;
  final int theme;
  const _WorkCover({required this.name,required this.author,this.compact=false,this.theme=0,this.showTitle=true});
  @override Widget build(BuildContext context)=>ClipRRect(borderRadius:BorderRadius.circular(compact?10:15),child:Stack(fit:StackFit.expand,children:[
    CustomPaint(painter:_WorkCoverArt(theme:theme,compact:compact)),
    if(compact&&showTitle)Align(alignment:Alignment.bottomCenter,child:Padding(padding:const EdgeInsets.fromLTRB(4,0,4,13),child:Text(name,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.white,fontSize:8)))),
    if(!compact)Padding(padding:const EdgeInsets.fromLTRB(12,20,12,18),child:Column(children:[
      const Text('MUSE ORIGINAL',style:TextStyle(color:Color(0xffe6daed),fontSize:10,letterSpacing:3)),
      const Spacer(flex:3),
      Text(name,textAlign:TextAlign.center,maxLines:2,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Colors.white,fontSize:24,fontWeight:FontWeight.w400,letterSpacing:3)),
      if(author!='未署名')...[
        const SizedBox(height:8),Text(author,textAlign:TextAlign.center,maxLines:1,overflow:TextOverflow.ellipsis,style:const TextStyle(color:Color(0xffe6daed),fontSize:11,letterSpacing:2))
      ],
      const Spacer(flex:5),
      const Text('我的音乐作品',textAlign:TextAlign.center,style:TextStyle(color:Color(0xffe6daed),fontSize:12,letterSpacing:2))
    ]))
  ]));
}
class _WorkCoverArt extends CustomPainter{
  final int theme;final bool compact;
  const _WorkCoverArt({this.theme=0,this.compact=false});
  @override void paint(Canvas canvas,Size size){
    final w=size.width,h=size.height,rect=Offset.zero&size;
    final colors=[
      [const Color(0xff27213b),const Color(0xff887992),const Color(0xff292737)],
      [const Color(0xff354a44),const Color(0xff708c7b),const Color(0xff30383a)],
      [const Color(0xff714f4c),const Color(0xffb28c78),const Color(0xff3c303a)]
    ][theme.clamp(0,2).toInt()];
    final moon=theme==1?const Color(0xffe2e2c9):const Color(0xffead8c7);
    canvas.drawRect(rect,Paint()..shader=LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:colors).createShader(rect));
    canvas.drawCircle(Offset(w*.75,h*.24),w*.105,Paint()..color=moon);
    if(compact){
      canvas.drawPath(Path()..moveTo(0,h*.63)..lineTo(w*.26,h*.38)..lineTo(w*.50,h*.63)..lineTo(w*.76,h*.47)..lineTo(w,h*.68)..lineTo(w,h)..lineTo(0,h)..close(),Paint()..color=colors[2].withValues(alpha:.66));
      canvas.drawPath(Path()..moveTo(0,h*.80)..lineTo(w*.27,h*.61)..lineTo(w*.55,h*.80)..lineTo(w*.80,h*.65)..lineTo(w,h*.77)..lineTo(w,h)..lineTo(0,h)..close(),Paint()..color=colors[2]);
      return;
    }
    final star=Paint()..color=const Color(0xfff0e2e7).withValues(alpha:.50);
    for(var i=0;i<21;i++){
      final x=w*((i*37+11)%97)/100,y=h*(.17+((i*13)%27)/100);
      canvas.drawCircle(Offset(x,y),i%5==0?1.0:.5,star);
    }
    canvas.drawPath(Path()..moveTo(0,h*.49)..lineTo(w*.18,h*.40)..lineTo(w*.32,h*.47)..lineTo(w*.49,h*.43)..lineTo(w*.64,h*.50)..lineTo(w,h*.44)..lineTo(w,h*.57)..lineTo(0,h*.57)..close(),Paint()..color=colors[2].withValues(alpha:.58));
    final water=Rect.fromLTRB(0,h*.51,w,h);
    canvas.drawRect(water,Paint()..shader=LinearGradient(begin:Alignment.topCenter,end:Alignment.bottomCenter,colors:[colors[1].withValues(alpha:.34),colors[2]]).createShader(water));
    final ripples=Paint()..style=PaintingStyle.stroke..color=const Color(0xffe4d4df).withValues(alpha:.21)..strokeWidth=.8..strokeCap=StrokeCap.round;
    for(var i=0;i<24;i++){
      final x=w*((i*39)%91)/100,y=h*(.54+i*.014),dx=w*(.055+((i*11)%14)/100);
      canvas.drawPath(Path()..moveTo(x,y)..quadraticBezierTo(x+dx*.5,y-h*.007,math.min(w,x+dx),y),ripples);
    }
    for(var i=0;i<12;i++){
      final y=h*(.52+i*.022),dx=w*(.02+i*.013);
      canvas.drawLine(Offset(w*.75-dx/2,y),Offset(w*.75+dx/2,y),ripples);
    }
    canvas.drawPath(Path()..moveTo(0,h*.86)..cubicTo(w*.16,h*.70,w*.30,h*.87,w*.44,h*.90)..cubicTo(w*.64,h*.96,w*.88,h*.89,w,h*.86)..lineTo(w,h)..lineTo(0,h)..close(),Paint()..color=const Color(0xff242132));
  }
  @override bool shouldRepaint(covariant _WorkCoverArt old)=>theme!=old.theme||compact!=old.compact;
}

class _ResultWaveArt extends CustomPainter{
  final List<double> samples;
  const _ResultWaveArt(this.samples);
  @override void paint(Canvas canvas,Size size){
    if(samples.isEmpty||size.width<=0)return;
    final n=math.max(1,(size.width/4).floor()),p=Paint()..color=const Color(0xffc6a9e8)..strokeCap=StrokeCap.round..strokeWidth=2.4;
    for(var i=0;i<n;i++){
      final a=samples[(i*samples.length/n).floor()].clamp(0,1).toDouble();
      final h=math.max(1.0,a*size.height*.85),x=(i+.5)*size.width/n;
      canvas.drawLine(Offset(x,(size.height-h)/2),Offset(x,(size.height+h)/2),p);
    }
  }
  @override bool shouldRepaint(covariant _ResultWaveArt old)=>old.samples!=samples;
}
class _BrokenRecordArt extends CustomPainter{
  const _BrokenRecordArt();
  @override void paint(Canvas canvas,Size size){
    final center=Offset(size.width/2,size.height*.47),r=size.shortestSide*.40;
    canvas.drawCircle(center,r*1.48,Paint()..shader=const RadialGradient(colors:[Color(0x66e3d5f7),Color(0x00e3d5f7)]).createShader(Rect.fromCircle(center:center,radius:r*1.48)));
    canvas.drawOval(Rect.fromCenter(center:center+Offset(0,r*1.19),width:r*1.5,height:r*.15),Paint()..color=const Color(0xffe2daed));
    canvas.save();canvas.translate(center.dx,center.dy);
    final rect=Rect.fromCircle(center:Offset.zero,radius:r);
    canvas.drawCircle(Offset.zero,r,Paint()..shader=const LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomRight,colors:[Color(0xffac96cf),Color(0xff625078)]).createShader(rect));
    for(var i=4;i<13;i++){canvas.drawCircle(Offset.zero,r*i/13,Paint()..style=PaintingStyle.stroke..color=Colors.white.withValues(alpha:.23));}
    canvas.drawCircle(Offset.zero,r*.32,Paint()..color=const Color(0xffd6c3ef));
    canvas.drawCircle(Offset.zero,r*.055,Paint()..color=const Color(0xff8063a8));
    canvas.drawPath(Path()..moveTo(-r*.20,-r)..lineTo(-r*.25,-r*.60)..lineTo(r*.07,-r*.40)..lineTo(-r*.09,0)..lineTo(r*.18,r*.30)..lineTo(r*.02,r*.63)..lineTo(r*.21,r*.98),Paint()..color=pale..strokeWidth=3..style=PaintingStyle.stroke..strokeJoin=StrokeJoin.round);
    canvas.restore();
    final note=Paint()..color=const Color(0xffc6b3e2);
    for(final q in [center+Offset(r*1.20,-r*.53),center+Offset(-r*1.27,r*.45)]){
      canvas.drawOval(Rect.fromCenter(center:q,width:14,height:10),note);
      canvas.drawRect(Rect.fromLTWH(q.dx+4,q.dy-26,3,26),note);
      canvas.drawPath(Path()..moveTo(q.dx+7,q.dy-26)..lineTo(q.dx+19,q.dy-23)..lineTo(q.dx+7,q.dy-18)..close(),note);
    }
    for(final p in [Offset(size.width*.2,size.height*.24),Offset(size.width*.81,size.height*.7),Offset(size.width*.84,size.height*.2)]){
      canvas.drawLine(p-const Offset(5,0),p+const Offset(5,0),Paint()..color=const Color(0xffb9a0df)..strokeWidth=1.5);canvas.drawLine(p-const Offset(0,5),p+const Offset(0,5),Paint()..color=const Color(0xffb9a0df)..strokeWidth=1.5);
    }
  }
  @override bool shouldRepaint(covariant _BrokenRecordArt oldDelegate)=>false;
}
