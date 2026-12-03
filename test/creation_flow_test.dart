import 'package:flutter_test/flutter_test.dart';
import 'package:muse/creation_flow.dart';
void main(){
  test('quick handoff retains original request ID and snapshot',(){
    final lyric=<String,dynamic>{'id':'lyrics-id','quick_music':{
      'id':'music-id','group_id':'music-id','submitted':false,'server':'https://example.com',
      'draft':{'prompt':'下雨天喝咖啡','duration':60,'lyrics':'','style':'自动','voice':'自动','instrumental':false}
    }};
    final a=quickMusicJob(lyric,'[Verse]\n雨落下');
    final b=quickMusicJob(lyric,'[Verse]\n雨落下');
    expect(a['id'],b['id']);
    expect(a['id'],'music-id');
    expect(a['payload']['lyrics'],'[Verse]\n雨落下');
    expect(a['payload']['audio_duration'],60);
    expect(a['payload']['batch_size'],1);
    expect(a['lyrics_origin'],'generated');
    expect(lyric['quick_music']['draft']['lyrics'],'');
  });
  test('variants group by identity, not display title',(){
    final items=<Map<String,dynamic>>[
      {'file':'a.mp3','name':'咖啡','group_id':'group1'},
      {'file':'b.mp3','name':'咖啡改版','group_id':'group1'},
      {'file':'c.mp3','name':'咖啡','group_id':'group2'},
      {'file':'d.mp3','name':'咖啡'}
    ];
    expect(groupedWorks(items,'咖啡').map((g)=>g.length).toList(),[2,1,1]);
    expect(groupedWorks(items,'改版').single.length,2);
  });
}
