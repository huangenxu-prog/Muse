import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'muse_network.dart';

class AceRequestError implements Exception {
  final int code; final String message;
  const AceRequestError(this.code,this.message);
  @override String toString()=>message;
}

class AceTaskCancelled implements Exception { const AceTaskCancelled(); }

class AceTaskFailed implements Exception {
  final String message;
  const AceTaskFailed(this.message);
  @override String toString() => message;
}

class AceApi {
  final Uri base;
  final String key;
  final http.Client client;
  factory AceApi(String address,{String key='',http.Client? client,String? lanHost,void Function(String)? onRoute}){
    final base=Uri.parse(address.trim());
    if (!['http', 'https'].contains(base.scheme) || base.host.isEmpty ||
        base.userInfo.isNotEmpty || base.hasQuery || base.hasFragment ||
        (base.path.isNotEmpty && base.path != '/')) {
      throw const FormatException('请输入完整服务器地址，例如 http://192.168.1.100:8001');
    }
    if (base.scheme == 'http' && !_local(base.host)) {
      throw const FormatException('非局域网服务器必须使用 HTTPS');
    }
    return AceApi._(base,key,client??museClient(base,lanHost:lanHost,onRoute:onRoute));
  }
  AceApi._(this.base,this.key,this.client);
  static bool _local(String host) {
    final p = host.split('.').map(int.tryParse).toList();
    return host == 'localhost' || host == '::1' || host.endsWith('.local') ||
        (p.length == 4 && p.every((x) => x != null && x >= 0 && x <= 255) &&
         (p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) ||
          (p[0] == 172 && p[1]! >= 16 && p[1]! <= 31) ||
          (p[0] == 100 && p[1]! >= 64 && p[1]! <= 127)));
  }
  Map<String, String> get headers => {
    'Content-Type': 'application/json',
    if (key.isNotEmpty) 'Authorization': 'Bearer $key',
  };
  Future<dynamic> _request(String path, [Map<String,dynamic>? body, Duration timeout = const Duration(seconds: 90)]) async {
    final uri = base.resolve(path);
    final req = http.Request(body == null ? 'GET' : 'POST', uri)
      ..headers.addAll(headers)
      ..followRedirects = false;
    if (body != null) req.body = jsonEncode(body);
    final res = await client.send(req).then(http.Response.fromStream)
        .timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String message='服务器 HTTP ${res.statusCode}';
      try{final value=jsonDecode(utf8.decode(res.bodyBytes));if(value is Map && value['detail'] is String)message=value['detail'] as String;}catch(_){}
      throw AceRequestError(res.statusCode,message);
    }
    final json = jsonDecode(utf8.decode(res.bodyBytes));
    if (json is Map && json['code'] != null && json['code'] != 200) {
      throw Exception(json['error'] ?? '服务端请求失败');
    }
    return json is Map && json.containsKey('data') ? json['data'] : json;
  }
  String taskState='';
  int ahead=0;
  Future<void> health() async { await _request('/health',null,const Duration(seconds:15)); }
  Future<Map<String,dynamic>> engineHealth() async=>Map<String,dynamic>.from(await _request('/health',null,const Duration(seconds:15)) as Map);
  Future<Map<String,dynamic>> engineStats() async=>Map<String,dynamic>.from(await _request('/v1/muse/stats') as Map);
  Future<bool> supportsGateway() async { final data=await _request('/health'); return data is Map && data['gateway']==true && data['idempotent_submit']==true; }
  Future<Map<String,dynamic>> promptTemplates({bool brief=false}) async {
    final raw=await _request('/v1/muse/prompt-templates?brief='+brief.toString(),null,const Duration(seconds:15));
    if(raw is! Map || raw['version']!=1 || raw['templates'] is! List) throw const FormatException('不支持的模板库格式');
    final rows=raw['templates'] as List;
    final ids=<String>{};
    for(final row in rows){
      if(row is! Map || row['id'] is! String || (row['id'] as String).isEmpty || !ids.add(row['id'] as String) || row['name'] is! String || row['scene'] is! String || row['tags'] is! List || (!brief && (row['caption'] is! String || row['lyrics'] is! String || row['default_scene'] is! String || row['tips'] is! List))) throw const FormatException('模板数据不完整');
    }
    if(raw['count']!=rows.length)throw const FormatException('模板数量不一致');
    return Map<String,dynamic>.from(raw);
  }
  Future<Map<String,dynamic>> compose({required String style,required String topic,String? mood}) async {
    if(style.isEmpty||topic.runes.length>100||(mood?.runes.length??0)>100)throw const FormatException('主题或情绪描述超过100字');
    final raw=await _request('/v1/muse/compose',{'style':style,'topic':topic,if(mood!=null&&mood.isNotEmpty)'mood':mood},const Duration(seconds:30));
    if(raw is! Map||raw['style']!=style||raw['caption'] is! String||raw['lyrics'] is! String||raw['notice'] is! String||raw['tips'] is! List)throw const FormatException('补全结果不完整');
    return Map<String,dynamic>.from(raw);
  }
  Future<String> submitLyrics(Map<String,dynamic> payload) async {
    final data=await _request('/v1/muse/lyrics_task',payload);
    if(data is! Map || data['task_id'] is! String) throw const FormatException('未收到歌词任务编号');
    return data['task_id'] as String;
  }
  Future<String> cancel(String id) async {
    final data=await _request('/v1/muse/cancel',{'task_id':id});
    if(data is! Map || data['state'] is! String) throw const FormatException('未收到取消状态');
    return data['state'] as String;
  }
  Future<Map<String,dynamic>> readConfig() async => Map<String,dynamic>.from(await _request('/v1/muse/config') as Map);
  Future<void> saveConfig(Map<String,dynamic> cfg) async { await _request('/v1/muse/config',cfg); }
  Future<String> createLyrics({required String prompt, required String style, required int duration, required String voice}) async {
    final data = await _request('/v1/muse/lyrics', {
      'prompt': prompt, 'style': style, 'duration': duration, 'voice': voice,
    }, const Duration(minutes: 10));
    final value = data is Map ? data['lyrics'] : null;
    if (value is! String || value.trim().isEmpty ||
        const ['[inst]', '[instrumental]'].contains(value.trim().toLowerCase())) {
      throw const FormatException('未获得有效歌词，请重试');
    }
    return value.trim();
  }
  static Map<String,dynamic> payload({
    required String prompt, required String lyrics, required bool instrumental,
    required int duration, required String voice,
    required String style,
  }) {
    final description = [prompt.trim(), style.trim(),
      if (!instrumental && voice != '自动') voice,
      if (!instrumental) 'Mandarin Chinese vocals',
      if (instrumental) 'instrumental, no vocals'].where((s) => s.isNotEmpty).join(', ');
    return {
      'prompt': description,
      'voice': instrumental ? 'auto' : (const {'male vocals':'male','female vocals':'female','male and female duet':'duet'}[voice] ?? 'auto'),
      'lyrics': instrumental ? '[Instrumental]' : lyrics.trim(),
      'audio_duration': duration,
      'vocal_language': instrumental ? 'unknown' : 'zh',
      'thinking': false,
      'use_cot_lyrics': false,
      'use_cot_caption': false,
      'use_cot_metas': false,
      'use_cot_language': false,
      'batch_size': 1,
      'audio_format': 'wav',
    };
  }
  Future<String> submit(Map<String,dynamic> payload) async {
    final data = await _request('/release_task', payload);
    if (data is! Map || data['task_id'] is! String) {
      throw const FormatException('服务器未返回任务 ID');
    }
    return data['task_id'] as String;
  }
  Future<List<Map<String,dynamic>>?> query(String id) async {
    final data = await _request('/query_result', {'task_id_list': [id]});
    if (data is! List || data.isEmpty) throw const FormatException('任务状态为空');
    final task = Map<String,dynamic>.from(data.first as Map);
    taskState=task['state']?.toString()??'';
    ahead=task['ahead'] is int ? task['ahead'] as int : 0;
    if(task['status']==3) throw const AceTaskCancelled();
    if (task['status'] == 2) throw AceTaskFailed('${task['result'] ?? ''}');
    if (task['status'] != 1) return null;
    final raw = task['result'];
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is! List || decoded.isEmpty) throw const FormatException('没有音频结果');
    return decoded.map((x) => Map<String,dynamic>.from(x as Map)).toList();
  }
  Future<Uint8List> download(String file) async {
    final uri = base.resolve(file);
    if (uri.origin != base.origin || uri.path != '/v1/audio') {
      throw const FormatException('不允许跨服务器下载音频');
    }
    final req = http.Request('GET', uri)..headers.addAll(headers)..followRedirects = false;
    final res = await client.send(req).then(http.Response.fromStream)
        .timeout(const Duration(minutes: 5));
    if (res.statusCode != 200 || res.bodyBytes.isEmpty) throw Exception('音频下载失败');
    return res.bodyBytes;
  }
  // Inspect the downloaded container instead of trusting a URL suffix.
  static String audioExtension(List<int> bytes) {
    bool magic(int offset, String value) =>
        bytes.length >= offset + value.length &&
        value.codeUnits.asMap().entries.every((e) => bytes[offset + e.key] == e.value);
    if ((magic(0, 'RIFF') || magic(0, 'RF64') || magic(0, 'RIFX')) && magic(8, 'WAVE')) {
      return 'wav';
    }
    if (magic(0, 'ID3') || (bytes.length >= 4 && bytes[0] == 0xff &&
        (bytes[1] & 0xe0) == 0xe0 && (bytes[1] & 0x06) == 0x02)) {
      return 'mp3';
    }
    throw const FormatException('服务器返回的文件不是可识别的 WAV 或 MP3 音频');
  }
  void close() => client.close();
}
