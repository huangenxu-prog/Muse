typedef PromptTemplate=Map<String,dynamic>;
String shortText(String text,int count)=>String.fromCharCodes(text.runes.take(count));
List<PromptTemplate> templateRows(Map<String,dynamic> data)=>(data['templates'] as List).map((x)=>Map<String,dynamic>.from(x as Map)).toList();
String displayStyle(String value){
  final cleaned=value.replaceAll(RegExp(r'\s*[（(]已验证[）)]'), '').trim();
  if(!RegExp(r'[\u3400-\u9fff]').hasMatch(cleaned))return cleaned;
  return cleaned.replaceFirst(RegExp(r'\s+[A-Za-z][A-Za-z0-9 /&+._-]*$'),'').trim();
}
String templateName(PromptTemplate item)=>displayStyle(item['name'].toString());
String templateDescription(PromptTemplate item,String topic,Map<String,dynamic> composition){
  final zh=(composition['caption_zh']??item['caption_zh']??'').toString().trim();
  if(zh.isNotEmpty&&RegExp(r'[\u3400-\u9fff]').hasMatch(zh))return zh;
  final tags=(item['tags'] as List? ?? []).map((v)=>v.toString()).where((v)=>RegExp(r'[\u3400-\u9fff]').hasMatch(v)).join('、');
  final scene=(item['scene']??'').toString();
  return '以「$topic」为创作主题，采用${templateName(item)}风格。'+(tags.isNotEmpty?'音乐特点：$tags。':RegExp(r'[\u3400-\u9fff]').hasMatch(scene)?'适合表达：$scene。':'');
}
bool isNumberedPinyin(String value){
  final plain=value.replaceAll(RegExp(r'\[[^\]\n]+\]'),'');
  final words=RegExp(r'\b[a-zA-ZüÜvV]+[1-5]\b').allMatches(plain).length;
  final han=RegExp(r'[\u3400-\u9fff]').allMatches(plain).length;
  return words>=4&&words>han;
}
String readableLyrics(Map<String,dynamic> row){
  for(final key in ['lyrics_zh','display_lyrics','original_lyrics','lyrics']){
    final original=(row[key]??'').toString().trim();
    if(original.isNotEmpty&&RegExp(r'[\u3400-\u9fff]').hasMatch(original)&&!isNumberedPinyin(original))return original;
  }
  if(row.values.any((v)=>v is String&&isNumberedPinyin(v)))throw const FormatException('歌词模型返回了拼音，未取得中文原文，请检查歌词模型后重试');
  throw const FormatException('歌词模型未返回有效中文汉字原文');
}
PromptTemplate? matchTemplate(List<PromptTemplate> rows,String topic){
  if(rows.isEmpty)return null;
  final normalized=topic.toLowerCase();
  int score(PromptTemplate row){
    final fields=[row['name'],row['scene'],...(row['tags'] as List? ?? [])].join(' ').toLowerCase();
    final words=fields.split(RegExp(r'[、，, /（）()·\s]+')).where((s)=>s.runes.length>=2);
    return words.fold<int>(0,(sum,w)=>sum+(normalized.contains(w)?w.runes.length:0));
  }
  final sorted=List<PromptTemplate>.of(rows)..sort((a,b)=>score(b).compareTo(score(a)));
  return sorted.first;
}
Map<String,dynamic> composeCached(PromptTemplate t,String topic,{String? mood}){
  final caption=t['caption'].toString();
  if('{scene}'.allMatches(caption).length!=1)throw const FormatException('模板场景占位符不合法');
  return {'style':t['id'],'name':t['name'],'caption':caption.replaceFirst('{scene}',mood?.isNotEmpty==true?mood!:t['default_scene'].toString())+(topic.isEmpty?'':' Theme: $topic.'),'lyrics':t['lyrics'],'topic':topic,'tips':t['tips'],'notice':'使用上次缓存的模板；歌词为骨架，请创作正文后再生成。'};
}
String templateLyricStyle(PromptTemplate item,Map<String,dynamic> composition){
  final tags=(item['tags'] as List? ?? []).join('、');
  final structure=RegExp(r'^\[[^\]\n]+\]',multiLine:true).allMatches(composition['lyrics'].toString()).map((m)=>m.group(0)).join(' ');
  return shortText('音乐风格：'+templateName(item)+'；'+tags+'；段落结构：'+structure+'。根据主题写完整原创歌词，不唱括号内的说明，不照抄模板示例。',500);
}
String resolveCaptionVoice(String caption,String voice,bool instrumental){
  if(!instrumental){
    if(voice=='自动')return caption;
    if(voice=='男声')return caption.replaceAll(RegExp(r'\bfemale\b',caseSensitive:false),'male');
    if(voice=='女声')return caption.replaceAll(RegExp(r'\bmale\b',caseSensitive:false),'female');
    if(voice=='男女合唱')return caption.replaceAll(RegExp(r'\b(?:female|male)\b',caseSensitive:false),'male and female');
  }
  final clean=caption.split(RegExp(r'(?<=[.!?])\s+')).where((s)=>!RegExp(r'\b(vocals?|vocalist|belting|falsetto|rap|harmon(?:y|ies)|ad-libs?|call-and-response)\b',caseSensitive:false).hasMatch(s)).join(' ');
  return clean.trim().isEmpty?'Instrumental music, no singing or spoken words.':clean;
}
const waitingLines=['好听的旋律，值得多等一会儿。','时间酝酿美酒，也酝酿好音乐。','灵感只需一瞬，好作品值得等待。','别着急，美好的事物都有自己的节奏。','有些旋律，值得我们慢慢等候。','千年的等待，只为此刻的天籁。'];
String waitingLine(String id)=>waitingLines[id.codeUnits.fold<int>(0,(a,b)=>a+b)%waitingLines.length];
),'').trim();
}
String templateName(PromptTemplate item)=>displayStyle(item['name'].toString());
String templateDescription(PromptTemplate item,String topic,Map<String,dynamic> composition){
  final zh=(composition['caption_zh']??item['caption_zh']??'').toString().trim();
  if(zh.isNotEmpty&&RegExp(r'[\u3400-\u9fff]').hasMatch(zh))return zh;
  final tags=(item['tags'] as List? ?? []).map((v)=>v.toString()).where((v)=>RegExp(r'[\u3400-\u9fff]').hasMatch(v)).join('、');
  final scene=(item['scene']??'').toString();
  return '以「$topic」为创作主题，采用${templateName(item)}风格。'+(tags.isNotEmpty?'音乐特点：$tags。':RegExp(r'[\u3400-\u9fff]').hasMatch(scene)?'适合表达：$scene。':'');
}
bool isNumberedPinyin(String value){
  final plain=value.replaceAll(RegExp(r'\[[^\]\n]+\]'),'');
  final words=RegExp(r'\b[a-zA-ZüÜvV]+[1-5]\b').allMatches(plain).length;
  final han=RegExp(r'[\u3400-\u9fff]').allMatches(plain).length;
  return words>=4&&words>han;
}
String readableLyrics(Map<String,dynamic> row){
  final original=(row['lyrics_zh']??row['display_lyrics']??row['original_lyrics']??row['lyrics']??'').toString().trim();
  if(original.isEmpty)throw const FormatException('歌词为空');
  if(isNumberedPinyin(original))throw const FormatException('歌词模型返回了拼音，未取得中文原文，请检查歌词模型后重试');
  return original;
}
PromptTemplate? matchTemplate(List<PromptTemplate> rows,String topic){
  if(rows.isEmpty)return null;
  final normalized=topic.toLowerCase();
  int score(PromptTemplate row){
    final fields=[row['name'],row['scene'],...(row['tags'] as List? ?? [])].join(' ').toLowerCase();
    final words=fields.split(RegExp(r'[、，, /（）()·\s]+')).where((s)=>s.runes.length>=2);
    return words.fold<int>(0,(sum,w)=>sum+(normalized.contains(w)?w.runes.length:0));
  }
  final sorted=List<PromptTemplate>.of(rows)..sort((a,b)=>score(b).compareTo(score(a)));
  return sorted.first;
}
Map<String,dynamic> composeCached(PromptTemplate t,String topic,{String? mood}){
  final caption=t['caption'].toString();
  if('{scene}'.allMatches(caption).length!=1)throw const FormatException('模板场景占位符不合法');
  return {'style':t['id'],'name':t['name'],'caption':caption.replaceFirst('{scene}',mood?.isNotEmpty==true?mood!:t['default_scene'].toString())+(topic.isEmpty?'':' Theme: $topic.'),'lyrics':t['lyrics'],'topic':topic,'tips':t['tips'],'notice':'使用上次缓存的模板；歌词为骨架，请创作正文后再生成。'};
}
String templateLyricStyle(PromptTemplate item,Map<String,dynamic> composition){
  final tags=(item['tags'] as List? ?? []).join('、');
  final structure=RegExp(r'^\[[^\]\n]+\]',multiLine:true).allMatches(composition['lyrics'].toString()).map((m)=>m.group(0)).join(' ');
  return shortText('音乐风格：'+templateName(item)+'；'+tags+'；段落结构：'+structure+'。根据主题写完整原创歌词，不唱括号内的说明，不照抄模板示例。',500);
}
String resolveCaptionVoice(String caption,String voice,bool instrumental){
  if(!instrumental){
    if(voice=='自动')return caption;
    if(voice=='男声')return caption.replaceAll(RegExp(r'\bfemale\b',caseSensitive:false),'male');
    if(voice=='女声')return caption.replaceAll(RegExp(r'\bmale\b',caseSensitive:false),'female');
    if(voice=='男女合唱')return caption.replaceAll(RegExp(r'\b(?:female|male)\b',caseSensitive:false),'male and female');
  }
  final clean=caption.split(RegExp(r'(?<=[.!?])\s+')).where((s)=>!RegExp(r'\b(vocals?|vocalist|belting|falsetto|rap|harmon(?:y|ies)|ad-libs?|call-and-response)\b',caseSensitive:false).hasMatch(s)).join(' ');
  return clean.trim().isEmpty?'Instrumental music, no singing or spoken words.':clean;
}
const waitingLines=['好听的旋律，值得多等一会儿。','时间酝酿美酒，也酝酿好音乐。','灵感只需一瞬，好作品值得等待。','别着急，美好的事物都有自己的节奏。','有些旋律，值得我们慢慢等候。','千年的等待，只为此刻的天籁。'];
String waitingLine(String id)=>waitingLines[id.codeUnits.fold<int>(0,(a,b)=>a+b)%waitingLines.length];
