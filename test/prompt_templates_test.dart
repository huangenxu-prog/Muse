import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muse/ace_api.dart';
import 'package:muse/prompt_templates.dart';
void main(){
  test('reader lyrics hide technical markers and optionally translate song sections',(){
    const raw='[Intro - Filtered Female Vocal]\n[zh] 城市的灯火\n[Verse 1]\n装进旧背包\n[Chorus]\n夏夜的海风';
    final plain=lyricsForReading(raw);
    expect(plain,contains('城市的灯火'));
    expect(plain,isNot(contains('Filtered')));
    expect(plain,isNot(contains('[zh]')));
    expect(plain,isNot(contains('[Chorus]')));
    final sections=lyricsForReading(raw,sections:true);
    expect(sections,contains('【前奏】'));
    expect(sections,contains('【主歌1】'));
    expect(sections,contains('【副歌】'));
    expect(sections,isNot(contains('Filtered')));
    expect(raw,contains('[Chorus]'));
  });
  test('creation errors are readable without exposing raw technical details',(){
    expect(friendlyCreationError(Exception('SocketException: connection refused')),contains('检查网络'));
    expect(friendlyCreationError(Exception('歌词模型返回了拼音')),contains('中文歌词'));
    expect(friendlyCreationError(Exception('traceback token abc')),isNot(contains('traceback')));
  });

  final row=<String,dynamic>{'id':'new-style','name':'民谣','scene':'故乡、旅途','tags':['木吉他'],'default_scene':'warm','caption':'Folk guitar. {scene}','lyrics':'[Verse]\n示例','tips':['原创']};
  test('dynamic id, cache and skeleton',(){
    expect(matchTemplate([{'id':'other','name':'电子','scene':'派对','tags':[]},row],'回到故乡')?['id'],'new-style');
    final c=composeCached(row,'故乡');
    expect(c['caption'],'Folk guitar. warm Theme: 故乡.');
    expect(c['lyrics'],row['lyrics']);
    expect(templateLyricStyle(row,c),contains('[Verse]'));
    expect(waitingLine('abc'),waitingLine('abc'));
  });
  test('frozen API paths and authentication',()async{
    final api=AceApi('http://192.168.1.10:8001',key:'test',client:MockClient((r)async{
      expect(r.headers['authorization'],'Bearer test');
      final data=r.method=='GET'?{'version':1,'count':1,'templates':[row]}:composeCached(row,'故乡');
      if(r.method=='GET'){expect(r.url.path,'/v1/muse/prompt-templates');expect(r.url.queryParameters['brief'],'false');}
      else{expect(r.url.path,'/v1/muse/compose');expect(jsonDecode(r.body),{'style':'new-style','topic':'故乡'});}
      return http.Response(jsonEncode({'code':200,'data':data}),200,headers:{'content-type':'application/json; charset=utf-8'});
    }));
    addTearDown(api.close);
    expect(templateRows(await api.promptTemplates()).single['id'],'new-style');
    expect((await api.compose(style:'new-style',topic:'故乡'))['lyrics'],row['lyrics']);
    await expectLater(api.compose(style:'new-style',topic:List.filled(101,'雨').join()),throwsFormatException);
  });
}
