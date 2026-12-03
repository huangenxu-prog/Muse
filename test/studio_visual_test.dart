import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:muse/muse_media.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:muse/main.dart';
import 'visual_test_support.dart';

class _VisualPathProvider extends PathProviderPlatform {
  @override Future<String?> getApplicationDocumentsPath() async => '/visual-fixtures';
}

const sampleLyrics = '[Verse]\n城市的灯火 装进旧背包\n沿着海岸线 慢慢地寻找\n那些没说完 遗忘的拥抱\n就让晚风替我 轻轻收藏\n\n[Chorus]\n夏夜的海风 吹散了孤单\n让所有故事 都有个答案\n不再问远方 还有多遥远\n只愿这一刻 心里有晴天';
const templateNames = ['梦幻独立流行','抒情流行','民谣叙事','电子舞曲','说唱','摇滚','古风'];
List<Map<String,dynamic>> fixtureTemplates() => [
  for (var i=0;i<templateNames.length;i++)
    {'id':'style$i','name':templateNames[i],'scene':'温柔、治愈、释怀',
     'tags':['温柔','治愈','释怀'],'caption':'Warm music. {scene}', 'default_scene':'sea at night','lyrics':'[Verse]','tips':[]},
];
Map<String,dynamic> fixtureWork(String file,String title,String group,{String style='梦幻独立流行',String voice='女声',int duration=180,int cover=0}) => {
  'file':file,'name':title,'group_id':group,'cover_theme':cover,'duration':duration,'author':'',
  'lyrics':sampleLyrics,'draft':{'name':title,'prompt':'夏天的海边，告别过去，重新开始。','lyrics':sampleLyrics,'template_name':style,'style':style,'voice':voice,'duration':duration,'instrumental':false}
};
Map<String,dynamic> fixtureJob(String phase) => {
  'id':'visual-fixture','kind':'music','phase':phase,'submitted':true,
  'created':DateTime.now().subtract(const Duration(minutes:2,seconds:36)).toIso8601String(),
  'name':'夏夜的海风','description':'夏天的海边，告别过去，重新开始。',
  'message':phase=='failed'?'测试场景：服务器返回生成失败':'正在生成音乐',
  'lyrics_origin':'generated',
  'draft':{'template_name':'梦幻独立流行','voice':'女声','duration':180,'lyrics':sampleLyrics}
};
Future<(GlobalKey,dynamic)> mountStudio(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.binding.setSurfaceSize(const Size(393,852));
  addTearDown(()=>tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({'server_lan':'','server_public':''});
  FlutterSecureStorage.setMockInitialValues({});
  final root=GlobalKey();
  await tester.pumpWidget(visualApp(root,const Studio()));
  await tester.pumpAndSettle();
  final dynamic studio=tester.state(find.byType(Studio));
  studio.setState((){
    studio.templates=fixtureTemplates();
    studio.templateId='style0';
    studio.duration=180;
    studio.voice='女声';
    studio.ready=true;
    studio.works=<Map<String,dynamic>>[
      fixtureWork('task_visual-fixture_0.wav','夏夜的海风','sea'),
      fixtureWork('sea2.wav','夏夜的海风','sea',style:'民谣',voice:'男声',duration:178),
      fixtureWork('sea3.wav','夏夜的海风','sea',style:'钢琴',duration:182),
      fixtureWork('human.wav','人间半醒','human',style:'民谣叙事',duration:178,cover:1),
      fixtureWork('coffee.wav','我要喝咖啡','coffee',style:'爵士',duration:60,cover:2),
    ];
  });
  await tester.pump(const Duration(milliseconds:250));
  return (root,studio);
}
Future<void> closeRoute(WidgetTester tester) async {
  final nav=tester.state<NavigatorState>(find.byType(Navigator).first);
  if(nav.canPop())nav.pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds:450));
}
Future<void> reveal(WidgetTester tester,Finder target) async {
  if(target.evaluate().isEmpty){
    final list=find.byType(ListView).hitTestable().last;
    final scroll=find.descendant(of:list,matching:find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(target,200,scrollable:scroll,maxScrolls:12);
  }
  await tester.ensureVisible(target);
  await tester.pump();
}
Future<void> finishStudio(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds:250));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds:1));
}

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadVisualFonts);
  final originalPaths=PathProviderPlatform.instance;
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp((){
    PathProviderPlatform.instance=_VisualPathProvider();
    // Controlled waveform fixture: this asserts the UI renders the native response,
    // not that iOS audio decoding has been exercised by a widget test.
    messenger.setMockMethodCallHandler(MuseMedia.channel,(call) async {
      if(call.method=='audioInfo')return <String,dynamic>{'duration':180.0,'samples':List<double>.generate(600,(i)=>.15+((i*7)%19)/24)};
      throw PlatformException(code:'UNEXPECTED_TEST_CALL',message:call.method);
    });
  });
  tearDown((){
    PathProviderPlatform.instance=originalPaths;
    messenger.setMockMethodCallHandler(MuseMedia.channel,null);
  });
  testWidgets('lyric history retains all outcomes and completion requires acknowledgement',(tester)async{
    final (root,studio)=await mountStudio(tester);
    for(final phase in ['succeeded','failed','cancelled']){
      final job=<String,dynamic>{'id':'lyric-$phase','kind':'lyrics','phase':phase,'description':'测试歌词 $phase','created':'2026-12-03T12:00:00','payload':{'prompt':'测试歌词','duration':60},if(phase=='succeeded')'history_lyrics':sampleLyrics};
      studio.upsertLyricAttempt(job);
      studio.upsertLyricAttempt(job);
    }
    expect(studio.lyricHistory.length,3);
    await studio.persistLyricHistory();
    unawaited(studio.showLyricHistory() as Future<void>);
    await tester.pumpAndSettle();
    expect(find.text('歌词历史'),findsOneWidget);
    expect(find.text('已完成'),findsOneWidget);
    expect(find.text('创作失败'),findsOneWidget);
    expect(find.text('已取消'),findsOneWidget);
    expect(find.text('再次创作'),findsWidgets);
    final delete=find.byTooltip('删除记录').first;
    await tester.ensureVisible(delete);await tester.tap(delete);await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));await tester.pumpAndSettle();
    expect(studio.lyricHistory.length,2);
    expect(find.text('已取消'),findsNothing);
    await closeRoute(tester);
    studio.lyricCompletionId='lyric-succeeded';
    unawaited(studio.presentLyricCompletion() as Future<void>);
    await tester.pumpAndSettle();
    expect(find.text('歌词创作完成'),findsOneWidget);
    await capture(tester,root,'06-lyrics-completion');
    await tester.pump(const Duration(seconds:8));
    expect(find.text('歌词创作完成'),findsOneWidget);
    await tester.tap(find.text('查看歌词'));await tester.pumpAndSettle();
    expect(find.text('歌词作品'),findsOneWidget);
    expect(studio.lyricCompletionId,isNull);
    await closeRoute(tester);
    expect(tester.takeException(),isNull);
    await finishStudio(tester);
  });
  testWidgets('work detail stays open after cancelling a menu edit and closing a submenu',(tester)async{
    final (_,studio)=await mountStudio(tester);
    final song=studio.works.first as Map<String,dynamic>;
    unawaited(studio.workDetails(song) as Future<void>);
    await tester.pumpAndSettle();
    expect(find.text('作品详情'),findsOneWidget);
    await tester.tap(find.byTooltip('作品操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    expect(find.text('重命名'),findsOneWidget);
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.text('作品详情'),findsOneWidget);
    expect(song['name'],'夏夜的海风');
    await tester.tap(find.byTooltip('作品操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.text('作品详情'),findsOneWidget);
    await closeRoute(tester);
    expect(tester.takeException(),isNull);
    await finishStudio(tester);
  });
  testWidgets('settings and custom creation back preserve draft',(tester)async{
    final (_,studio)=await mountStudio(tester);
    studio.setState((){studio.tab=0;studio.customCreation=true;studio.prompt.text='保留我的创作';});
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回灵感创作'));
    await tester.pumpAndSettle();
    expect(studio.customCreation,false);
    expect(studio.prompt.text,'保留我的创作');
    expect(tester.takeException(),isNull);
    await finishStudio(tester);
  });
  testWidgets('inline lyric waiting keeps custom creation and credit fields available',(tester)async{
    final (_,studio)=await mountStudio(tester);
    studio.setState((){
      studio.tab=0;studio.customCreation=true;studio.templateMode=false;
      studio.prompt.text='一杯咖啡';studio.lyrics.text='原有歌词';
      studio.inlineLyricStarting=true;studio.busy=true;
    });
    await tester.pump(const Duration(milliseconds:200));
    await reveal(tester,find.text('正在为你写词'));
    expect(find.text('正在为你写词'),findsOneWidget);
    expect(find.text('音乐创作'),findsNothing);
    expect(studio.lyrics.text,'原有歌词');
    await reveal(tester,find.text('作品名称与署名'));
    await tester.tap(find.text('作品名称与署名'));
    await tester.pump(const Duration(milliseconds:350));
    final credit=find.byWidgetPredicate((w)=>w is TextField&&w.decoration?.hintText=='歌曲名称');
    await reveal(tester,credit);
    expect(tester.widget<TextField>(credit).enabled,isTrue);
    await tester.enterText(credit,'咖啡时光');
    studio.setState((){
      studio.inlineLyricStarting=false;studio.busy=false;
      studio.lyrics.text='晨光落在窗台';studio.inlineLyricNote='歌词已写好';
    });
    await tester.pump(const Duration(milliseconds:350));
    await reveal(tester,find.text('歌词已写好'));
    expect(find.text('歌词已写好'),findsOneWidget);
    expect(studio.lyrics.text,'晨光落在窗台');
    expect(studio.songName.text,'咖啡时光');
    expect(studio.customCreation,true);
    expect(tester.takeException(),isNull);
    await finishStudio(tester);
  });
  testWidgets('player shows entire record and all controls on one screen with a long song title',(tester)async{
    final (_,studio)=await mountStudio(tester);
    final song=Map<String,dynamic>.from(studio.works.first as Map);
    song['name']='写一首关于一个人深夜独处、安静释怀的歌，温柔而有故事感。';
    studio.setState((){studio.playing=song['file'];studio.currentTrack.value=song;});
    await tester.pump();
    unawaited(studio.showPlayer(song) as Future<void>);
    await tester.pumpAndSettle();
    final controls=find.byKey(const ValueKey('muse-player-controls'));
    final record=find.byKey(const ValueKey('muse-player-record'));
    expect(controls.hitTestable(),findsOneWidget);
    expect(find.text('查看完整歌词').hitTestable(),findsOneWidget);
    final screen=tester.getRect(find.byType(Scaffold).last);
    expect(tester.getRect(controls).bottom,lessThanOrEqualTo(screen.bottom));
    final scroll=tester.state<ScrollableState>(find.ancestor(of:record,matching:find.byType(Scrollable)).first);
    expect(scroll.position.maxScrollExtent,lessThanOrEqualTo(1.0));
    expect(tester.takeException(),isNull);
    await closeRoute(tester);
    await finishStudio(tester);
  });
  testWidgets('production homepage, template and free form, works, detail, lyrics render without overflow',(tester)async{
    final (root,studio)=await mountStudio(tester);
    expect(find.text('寻找一点灵感'),findsOneWidget);
    await capture(tester,root,'01-home');
    studio.setState((){
      studio.customCreation=true;
      studio.templateMode=true;
      studio.themeTopic.text='夏天的海边，告别过去，重新开始。';
      studio.prompt.text='温暖的独立流行音乐，梦幻合成器、木吉他，轻柔的人声，副歌宽广而富有层次。';
      studio.composedId='style0';
      studio.composedTopic=studio.themeTopic.text;
    });
    await tester.pump(const Duration(milliseconds:250));
    expect(find.text('自定义创作'),findsOneWidget);
    expect(find.text('模板创作'),findsOneWidget);
    await capture(tester,root,'02-template-top');
    await reveal(tester,find.text('开始创作'));
    await tester.pump(const Duration(milliseconds:250));
    await capture(tester,root,'02-template-bottom');
    studio.setState((){studio.templateMode=false;});
    await tester.pump(const Duration(milliseconds:250));
    final formScroll=find.descendant(of:find.byType(ListView),matching:find.byType(Scrollable)).first;
    tester.state<ScrollableState>(formScroll).position.jumpTo(0);
    await tester.pump();
    await reveal(tester,find.text('自由创作'));
    await tester.pump();
    await capture(tester,root,'02-free');
    studio.setState((){studio.customCreation=false;studio.tab=1;});
    await tester.pump(const Duration(milliseconds:250));
    expect(find.text('我的作品'),findsOneWidget);
    await capture(tester,root,'05-library');
    final Map<String,dynamic> song=studio.works.first;
    unawaited(studio.workDetails(song) as Future<void>);
    await tester.pumpAndSettle();
    expect(find.text('作品详情'),findsOneWidget);
    await capture(tester,root,'05-detail');
    await reveal(tester,find.text('换一种感觉，重新演绎'));
    await tester.pump();
    await capture(tester,root,'05-detail-actions');
    await closeRoute(tester);
    studio.setState((){
      studio.playing=song['file'];
      studio.currentTrack.value=song;
    });
    await tester.pump();
    await capture(tester,root,'05-mini-player');
    unawaited(studio.showPlayer(song) as Future<void>);
    await tester.pumpAndSettle();
    expect(find.text('正在播放'),findsOneWidget);
    await capture(tester,root,'05-player');
    await reveal(tester,find.text('查看完整歌词'));
    await tester.tap(find.text('查看完整歌词'));
    await tester.pumpAndSettle();
    expect(find.text('完整歌词'),findsOneWidget);
    expect(find.text('返回播放'),findsOneWidget);
    await tester.drag(find.byType(ListView).last,const Offset(0,-700));
    await tester.pumpAndSettle();
    expect(find.text('返回播放').hitTestable(),findsOneWidget);
    await capture(tester,root,'05-full-lyrics');
    await tester.tap(find.text('返回播放'));
    await tester.pumpAndSettle();
    expect(find.text('正在播放'),findsOneWidget);
    expect(find.text('完整歌词'),findsNothing);
    await reveal(tester,find.text('查看完整歌词'));
    await tester.tap(find.text('查看完整歌词'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭歌词'));
    await tester.pumpAndSettle();
    expect(find.text('正在播放'),findsOneWidget);
    await closeRoute(tester);
    studio.setState((){
      studio.tab=2;studio.lyricTopic.text='夏夜的海风';studio.lyricStyle='style0';studio.lyricEmotion='释怀';studio.lyricDuration=180;
    });
    await tester.pump(const Duration(milliseconds:250));
    await capture(tester,root,'06-lyrics-top');
    await reveal(tester,find.text('开始写歌词'));
    await tester.pump();
    await capture(tester,root,'06-lyrics-bottom');
    studio.setState((){
      studio.lyricTitle='夏夜的海风';studio.lyricOutput.text=sampleLyrics;studio.lyricRecordId='visual-lyrics';
    });
    await tester.pump(const Duration(milliseconds:250));
    unawaited(studio.showLyricResult() as Future<void>);
    await tester.pumpAndSettle();
    expect(find.text('歌词作品'),findsOneWidget);
    await capture(tester,root,'06-result');
    await reveal(tester,find.text('把它变成一首歌'));
    await tester.pump();
    await capture(tester,root,'06-result-actions');
    await closeRoute(tester);
    expect(tester.takeException(),isNull);
    await finishStudio(tester);
  });
  testWidgets('actual creation, success and failure routes retain approved controls',(tester)async{
    final (root,studio)=await mountStudio(tester);
    final active=fixtureJob('running');
    studio.setState((){studio.musicJobs=<Map<String,dynamic>>[active];});
    await tester.pump();
    await capture(tester,root,'03-background-home');
    unawaited(studio.showTask(active) as Future<void>);
    await tester.pump();
    await tester.pump(const Duration(milliseconds:450));
    expect(find.text('正在创作你的音乐'),findsOneWidget);
    expect(find.byType(BottomSheet),findsNothing,reason:'Approved creation routes must be full-screen, not a bottom sheet');
    expect(find.text('歌词创作'),findsOneWidget);
    await capture(tester,root,'03-generating');
    await reveal(tester,find.text('后台创作'));
    await tester.pump();
    await capture(tester,root,'03-generating-actions');
    await closeRoute(tester);
    studio.setState((){studio.musicJobs=<Map<String,dynamic>>[];});
    await tester.pump(const Duration(milliseconds:400));
    unawaited(studio.showTask(fixtureJob('succeeded')) as Future<void>);
    await tester.pump();
    await tester.pump(const Duration(milliseconds:450));
    expect(find.text('属于你的音乐，诞生了。'),findsOneWidget);
    expect(find.byType(BottomSheet),findsNothing,reason:'Approved creation routes must be full-screen, not a bottom sheet');
    await tester.pump(const Duration(milliseconds:350));
    expect(find.byKey(const ValueKey('completed-audio-waveform')),findsOneWidget);
    await capture(tester,root,'04-completed');
    await reveal(tester,find.text('分享作品').last);
    await tester.pump();
    await capture(tester,root,'04-completed-actions');
    await closeRoute(tester);
    unawaited(studio.showTask(fixtureJob('failed')) as Future<void>);
    await tester.pump();
    await tester.pump(const Duration(milliseconds:450));
    expect(find.text('灵感，偶尔也会走神。'),findsOneWidget);
    expect(find.byType(BottomSheet),findsNothing,reason:'Approved creation routes must be full-screen, not a bottom sheet');
    await capture(tester,root,'08-failed');
    await reveal(tester,find.text('调整创作内容'));
    await tester.pump();
    await capture(tester,root,'08-failed-actions');
    await closeRoute(tester);
    expect(tester.takeException(),isNull);
    await finishStudio(tester);
  });
}
