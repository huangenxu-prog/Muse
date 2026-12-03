import 'ace_api.dart';
import 'prompt_templates.dart';
typedef Work = Map<String,dynamic>;
Work quickMusicJob(Work lyricJob,String text){
  final seed=Map<String,dynamic>.from(lyricJob['quick_music'] as Map);
  final d=Map<String,dynamic>.from(seed['draft'] as Map)..['lyrics']=text;
  return {...seed,'draft':d,'payload':AceApi.payload(
    prompt:d['template_mode']==true?resolveCaptionVoice(d['prompt'].toString(),(d['voice']??'自动').toString(),false):d['prompt'].toString(),lyrics:text,instrumental:false,
    duration:d['duration'] as int,voice:({'男声':'male vocals','女声':'female vocals','男女合唱':'male and female duet'}[d['voice']]??'自动'),style:(d['resolved_style']??'').toString()),
    'lyrics_origin':'generated','phase':'submitting','message':'歌词已完成，准备生成音乐…'};
}
String workGroup(Work w)=>(w['group_id']??w['file']).toString();
String workVersion(Work w){
  final d=w['draft'];
  if(d is! Map)return '原始版本';
  final style=(d['template_name']??d['style']??'自动').toString();
  final label=style=='自动'?'自由风格':style=='自定义'?(d['custom']??style).toString():displayStyle(style);
  final voice=d['instrumental']==true?'纯音乐':(d['voice']??'自动').toString()=='自动'?'自动人声':d['voice'].toString();
  return '$label · $voice';
}
List<List<Work>> groupedWorks(List<Work> works,String query){
  final groups=<String,List<Work>>{};
  final q=query.trim().toLowerCase();
  for(final w in works){groups.putIfAbsent(workGroup(w),()=>[]).add(w);}
  return groups.values.where((group)=>group.any((w)=>w['name'].toString().toLowerCase().contains(q))).toList();
}
