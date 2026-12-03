import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muse/ace_api.dart';
import 'package:muse/muse_network.dart';

void main() {
  test('Mac address migration does not change unrelated hosts or replay old jobs',(){
    expect(migrateMuseLanAddress('http://192.168.1.102:8001'),museLanAddress);
    expect(migrateMuseLanAddress('http://192.168.1.99:8001'),'http://192.168.1.99:8001');
    expect(isLegacyWindowsJob({'server':musePublicAddress,'submitted':false}),isTrue);
    expect(isLegacyWindowsJob({'server':'http://192.168.1.102:8001','submitted':true}),isTrue);
    expect(isLegacyWindowsJob({'server':musePublicAddress,'server_generation':museServerGeneration}),isFalse);
    expect(isLegacyWindowsJob({'server':'https://example.com'}),isFalse);
  });
  test('actual embedded MUSE CA parses into a private TLS context',(){
    // Not a MockClient: exercise the runtime's real certificate parser on CI.
    expect(museRootPem,startsWith('-----BEGIN CERTIFICATE-----\n'));
    expect(museTrustContext,returnsNormally);
    final client=HttpClient(context:museTrustContext());
    client.close(force:true);
  });
  test('pinned endpoint and private route are limited to exact configured origin',(){
    expect(isMusePublic(Uri.parse(musePublicAddress)),isTrue);
    expect(isMusePublic(Uri.parse('https://39.174.168.96:443')),isFalse);
    expect(isMusePublic(Uri.parse('https://example.com:8443')),isFalse);
    expect(isPrivateHost('192.168.1.108'),isTrue);
    expect(isMuseLan(Uri.parse(museLanAddress)),isTrue);
    expect(isPrivateHost('39.174.168.96'),isFalse);
  });
  test('same HTTPS origin falls back with unchanged idempotent submission',()async{
    final origin=Uri.parse(musePublicAddress);
    final id=List.filled(48,'a').join();
    final seen=<String>[];
    final routes=<String>[];
    final c=MuseRouteClient(origin:origin,lanClient:()=>MockClient((r)async{
      seen.add(r.body);
      expect(r.url.origin,origin.origin);
      throw const SocketException('network disconnected');
    }),publicClient:()=>MockClient((r)async{
      seen.add(r.body);
      expect(r.url.origin,origin.origin);
      expect(r.headers['authorization'],'Bearer test');
      return http.Response(jsonEncode({'code':200,'data':{'task_id':id}}),200);
    }),onRoute:routes.add);
    final a=AceApi(musePublicAddress,key:'test',client:c);
    addTearDown(a.close);
    expect(await a.submit({'client_request_id':id,'prompt':'test'}),id);
    expect(seen.length,2);expect(seen[0],seen[1]);expect(routes,['public']);
  });
  test('do not fall back after unauthorized response or replay non-idempotent request',()async{
    var publicCalls=0;
    final origin=Uri.parse(musePublicAddress);
    final c=MuseRouteClient(origin:origin,lanClient:()=>MockClient((r)async{
      if(r.method=='GET')return http.Response('Unauthorized',401);
      throw const SocketException('disconnected');
    }),publicClient:()=>MockClient((r)async{publicCalls++;return http.Response('{}',200);}));
    final a=AceApi(musePublicAddress,client:c);
    addTearDown(a.close);
    await expectLater(a.health(),throwsA(isA<AceRequestError>()));
    await expectLater(a.submit({'prompt':'no id'}),throwsA(isA<SocketException>()));
    expect(publicCalls,0);
  });
  test('HTTP is restricted to local addresses', () {
    expect(() => AceApi('http://example.com:8001'), throwsFormatException);
    expect(() => AceApi('http://192.168.1.10:8001').close(), returnsNormally);
  });
  test('instrumental and manual lyrics payload', () {
    final p = AceApi.payload(prompt:'piano', lyrics:'hello', instrumental:true,
      duration:30, voice:'自动', style:'古典');
    expect(p['lyrics'], '[Instrumental]');
    expect(p['thinking'], false);
    expect(p['audio_duration'], 30);
    expect(p['audio_format'], 'wav');
    expect(p.containsKey('sample_query'), false);
  });
  test('lyrics creation is separate from music submission', () async {
    final api = AceApi('http://192.168.1.10:8001',client:MockClient((r) async {
      expect(r.url.path,'/v1/muse/lyrics');
      expect(jsonDecode(r.body)['duration'],30);
      return http.Response(jsonEncode({'code':200,'data':{'lyrics':'[Verse]\\n咖啡香'}}),200,headers:{'content-type':'application/json; charset=utf-8'});
    }));
    addTearDown(api.close);
    final lyrics=await api.createLyrics(prompt:'咖啡店',style:'流行',duration:30,voice:'自动');
    expect(lyrics,contains('咖啡香'));
    final p=AceApi.payload(prompt:'咖啡店',lyrics:lyrics+'改',instrumental:false,duration:30,voice:'自动',style:'流行');
    expect(p['lyrics'],lyrics+'改');
    expect(p['thinking'],false);
    expect(p['use_cot_lyrics'],false);
    expect(p.containsKey('sample_query'),false);
  });
  test('submit, poll, download with bearer auth', () async {
    var count = 0;
    final api = AceApi('http://192.168.1.10:8001',key:'local-test',client:MockClient((r) async {
      expect(r.headers['authorization'], 'Bearer local-test');
      switch(r.url.path) {
        case '/health': return http.Response('{"status":"ok"}',200);
        case '/release_task': return http.Response('{"code":200,"data":{"task_id":"t"}}',200);
        case '/query_result':
          expect(jsonDecode(r.body)['task_id_list'], ['t']);
          count++;
          return http.Response(jsonEncode({'code':200,'data':[{'status': count==1?0:1,'result':jsonEncode([{'file':'/v1/audio?path=x','lyrics':'test'}])}]}),200);
        case '/v1/audio': return http.Response.bytes([1,2,3],200);
        default: return http.Response('not found',404);
      }
    }));
    addTearDown(api.close);
    await api.health();
    final id=await api.submit({'prompt':'test'});
    expect(id,'t');
    expect(await api.query(id),isNull);
    final result=await api.query(id);
    expect(await api.download(result!.first['file'] as String),[1,2,3]);
    await expectLater(api.download('https://example.com/v1/audio?path=x'),throwsFormatException);
  });
  test('identifies WAV and legacy MP3 by actual bytes', () {
    expect(AceApi.audioExtension([82,73,70,70,36,0,0,0,87,65,86,69]), 'wav');
    expect(AceApi.audioExtension([73,68,51,4,0,0]), 'mp3');
    expect(AceApi.audioExtension([255,251,144,0]), 'mp3');
    expect(() => AceApi.audioExtension(utf8.encode('{"error":"missing"}')), throwsFormatException);
    expect(() => AceApi.audioExtension([]), throwsFormatException);
  });
  test('queued lyrics and confirmed cancel', () async {
    final api=AceApi('http://192.168.1.10:8001',client:MockClient((r) async{
      if(r.url.path=='/v1/muse/lyrics_task')return http.Response('{"code":200,"data":{"task_id":"abc"}}',200);
      if(r.url.path=='/v1/muse/cancel')return http.Response('{"code":200,"data":{"state":"cancelling"}}',200);
      return http.Response('{"code":200,"data":[{"status":3,"state":"cancelled"}]}',200);
    }));
    addTearDown(api.close);
    expect(await api.submitLyrics({'prompt':'test'}),'abc');
    expect(await api.cancel('abc'),'cancelling');
    await expectLater(api.query('abc'),throwsA(isA<AceTaskCancelled>()));
  });
  test('server errors keep status and useful message', () async {
    final api=AceApi('http://192.168.1.10:8001',client:MockClient((r)async=>http.Response('{"detail":"queue full"}',429)));
    addTearDown(api.close);
    await expectLater(api.submit({'prompt':'x'}),throwsA(isA<AceRequestError>().having((e)=>e.code,'code',429)));
  });
  test('submission retry requires idempotent gateway capability', () async {
    for(final value in [false,true]){
      final api=AceApi('http://192.168.1.10:8001',client:MockClient((r) async =>
        http.Response(jsonEncode({'data':{'gateway':true,'idempotent_submit':value},'code':200}),200)));
      expect(await api.supportsGateway(),value);
      api.close();
    }
  });
  test('failed generation surfaces error', () async {
    final api = AceApi('http://192.168.1.10:8001',client:MockClient((_) async =>
      http.Response('{"code":200,"data":[{"status":2,"result":"failed"}]}',200)));
    addTearDown(api.close);
    await expectLater(api.query('t'),throwsException);
  });
}
