import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse/muse_media.dart';

Future<void> capture(WidgetTester tester,GlobalKey root,String name)async{
  await tester.pump();
  final boundary=root.currentContext!.findRenderObject() as RenderRepaintBoundary;
  await tester.runAsync(()async{
    final image=await boundary.toImage(pixelRatio:1);
    try{
      final data=await image.toByteData(format:ui.ImageByteFormat.png);
      final dir=Directory('test-output');await dir.create(recursive:true);
      await File('${dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List());
    }finally{image.dispose();}
  });
}

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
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
    await tester.pumpWidget(RepaintBoundary(key:root,child:MaterialApp(home:ShareVideoPage(
      work:work,file:File('fixture.wav'),cover:const ColoredBox(color:Colors.purple),
      previewClip:(a,b)async{previews++;expect(a>=0,true);expect(a+b<=180,true);},
      stopPreview:()async{stops++;},
    ))));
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
  testWidgets('export page preserves truthful format availability and four original cards',(tester)async{
    await tester.binding.setSurfaceSize(const Size(393,852));
    addTearDown(()=>tester.binding.setSurfaceSize(null));
    final root=GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key:root,child:MaterialApp(home:ExportPage(work:work,file:File('fixture.wav'),cover:const ColoredBox(color:Colors.purple)))));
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
