import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse/muse_media.dart';
import 'visual_test_support.dart';

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadVisualFonts);
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final work=<String,dynamic>{
    'name':'夏夜的海风','author':'测试署名','duration':180,
    'draft':{'template_name':'梦幻独立流行','voice':'女声','duration':180},
  };
  setUp((){
    // Test fixture only: native waveform extraction is tested separately on iOS.
    messenger.setMockMethodCallHandler(MuseMedia.channel,(call)async{
      if(call.method=='audioInfo')return <String,dynamic>{
        'duration':180.0,'samples':List<double>.generate(600,(i)=>(i%17)/17),
      };
      throw PlatformException(code:'UNEXPECTED_TEST_CALL',message:call.method);
    });
  });
  tearDown(()=>messenger.setMockMethodCallHandler(MuseMedia.channel,null));
  testWidgets('share screen renders, selects real bounds and rejects unavailable timed lyrics',(tester)async{
    await tester.binding.setSurfaceSize(const Size(393,852));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final root=GlobalKey();
    var previews=0,stops=0;
    await tester.pumpWidget(visualApp(root,ShareVideoPage(
      work:work,file:File('fixture.wav'),cover:const ColoredBox(color:Colors.purple),
      previewClip:(a,b)async{previews++;expect(a>=0,true);expect(a+b<=180,true);},
      stopPreview:()async{stops++;},
    )));
    await tester.pumpAndSettle();
    expect(find.text('分享作品'),findsOneWidget);
    expect(find.text('9:16 竖屏'),findsOneWidget);
    expect(find.text('暂无真实逐句时间轴，暂不可用'),findsOneWidget);
    await capture(tester,root,'share-top');
    await tester.ensureVisible(find.text('分享片段'));await tester.pumpAndSettle();
    await capture(tester,root,'share-options');
    await tester.tap(find.text('分享片段'));await tester.pumpAndSettle();
    expect(find.text('选择精彩片段'),findsOneWidget);
    expect(find.text('00:00 — 00:30'),findsOneWidget);
    await tester.tap(find.text('60 秒'));await tester.pumpAndSettle();
    expect(find.text('00:00 — 01:00'),findsOneWidget);
    await capture(tester,root,'clip-selection');
    await tester.tap(find.byTooltip('试听片段'));await tester.pump();
    expect(previews,1);
    await tester.pump(const Duration(seconds:60));await tester.pumpAndSettle();
    expect(stops,greaterThanOrEqualTo(2));
    await tester.ensureVisible(find.text('确定片段'));await tester.tap(find.text('确定片段'));await tester.pumpAndSettle();
    expect(find.text('60 秒'),findsOneWidget);
    expect(tester.takeException(),isNull);
  });
  testWidgets('video completion is independent of the system sharing callback',(tester)async{
    await tester.binding.setSurfaceSize(const Size(393,852));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final rendered=Completer<File>(),shared=Completer<void>();
    var shareCalls=0;
    await tester.pumpWidget(visualApp(GlobalKey(),ShareVideoPage(
      work:work,file:File('fixture.wav'),cover:const ColoredBox(color:Colors.purple),
      previewClip:(a,b)async{},stopPreview:()async{},
      renderVideo:(key,file,from,seconds){expect(seconds,30);return rendered.future;},
      shareVideo:(context,file){shareCalls++;return shared.future;},
    )));
    await tester.pumpAndSettle();
    final generate=find.text('生成音乐视频');
    await tester.ensureVisible(generate);await tester.pumpAndSettle();
    await tester.tap(generate);await tester.pumpAndSettle();
    expect(find.text('正在生成音乐视频…'),findsOneWidget);
    rendered.complete(File('fixture-video.mp4'));
    await tester.pumpAndSettle();
    expect(find.text('音乐视频已生成'),findsOneWidget);
    expect(find.text('正在生成音乐视频…'),findsNothing);
    expect(shareCalls,0);
    expect(tester.widget<IconButton>(find.byWidgetPredicate((w)=>w is IconButton&&w.icon is Icon&&(w.icon as Icon).icon==Icons.arrow_back_ios_new)).onPressed,isNotNull);
    await tester.ensureVisible(find.text('分享音乐视频'));await tester.tap(find.text('分享音乐视频'));await tester.pumpAndSettle();
    expect(shareCalls,1);
    expect(find.text('音乐视频已生成'),findsOneWidget);
    expect(find.text('正在生成音乐视频…'),findsNothing);
    shared.completeError(StateError('fixture share error'));
    await tester.pumpAndSettle();
    expect(find.textContaining('视频已生成，分享未完成'),findsOneWidget);
    expect(find.text('音乐视频已生成'),findsOneWidget);
    await tester.ensureVisible(find.text('显示创作者署名'));await tester.pumpAndSettle();
    await tester.tap(find.text('显示创作者署名'));await tester.pumpAndSettle();
    expect(find.text('生成音乐视频'),findsOneWidget);
    expect(find.text('音乐视频已生成'),findsNothing);
  });
  testWidgets('export page preserves truthful format availability and four original cards',(tester)async{
    await tester.binding.setSurfaceSize(const Size(393,852));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final root=GlobalKey();
    await tester.pumpWidget(visualApp(root,ExportPage(work:work,file:File('fixture.wav'),cover:const ColoredBox(color:Colors.purple))));
    await tester.pumpAndSettle();
    expect(find.text('导出作品'),findsOneWidget);
    expect(find.text('MP3 音频'),findsOneWidget);
    expect(find.text('当前源文件为 WAV，暂未提供 MP3 编码'),findsOneWidget);
    expect(find.text('WAV 音频'),findsOneWidget);
    expect(find.text('歌词文件'),findsOneWidget);
    expect(find.text('歌曲封面'),findsOneWidget);
    expect(find.text('导出完整作品包'),findsOneWidget);
    await capture(tester,root,'export');
    expect(tester.takeException(),isNull);
  });
}
