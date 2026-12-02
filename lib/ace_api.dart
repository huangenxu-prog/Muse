import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;

class AceTaskFailed implements Exception {
  final String message;
  const AceTaskFailed(this.message);
  @override String toString() => message;
}

class AceApi {
  final Uri base;
  final String key;
  final http.Client client;
  AceApi(String address, {this.key = '', http.Client? client})
      : base = Uri.parse(address.trim()), client = client ?? http.Client() {
    if (!['http', 'https'].contains(base.scheme) || base.host.isEmpty ||
        base.userInfo.isNotEmpty || base.hasQuery || base.hasFragment ||
        (base.path.isNotEmpty && base.path != '/')) {
      throw const FormatException('请输入完整服务器地址，例如 http://192.168.1.100:8001');
    }
    if (base.scheme == 'http' && !_local(base.host)) {
      throw const FormatException('非局域网服务器必须使用 HTTPS');
    }
  }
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
      throw Exception('服务器 HTTP ${res.statusCode}');
    }
    final json = jsonDecode(utf8.decode(res.bodyBytes));
    if (json is Map && json['code'] != null && json['code'] != 200) {
      throw Exception(json['error'] ?? '服务端请求失败');
    }
    return json is Map && json.containsKey('data') ? json['data'] : json;
  }
  Future<void> health() async { await _request('/health'); }
  Future<String> createLyrics({required String prompt, required String style, required int duration, required String voice}) async {
    final data = await _request('/v1/muse/lyrics', {
      'prompt': prompt, 'style': style, 'duration': duration, 'voice': voice,
    }, const Duration(minutes: 10));
    final value = data is Map ? data['lyrics'] : null;
    if (value is! String || value.trim().isEmpty || RegExp(r'^\s*\[(inst|instrumental)\]\s*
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
, caseSensitive:false).hasMatch(value)) {
      throw const FormatException('未获得有效歌词，请重试');
    }
    return value.trim();
  }
  static Map<String,dynamic> payload({
    required String prompt, required String lyrics, required bool instrumental,
    required bool autoLyrics, required int duration, required String voice,
    required String style,
  }) {
    final description = [prompt.trim(), style.trim(),
      if (!instrumental && voice != '自动') voice,
      if (!instrumental) 'Mandarin Chinese vocals',
      if (instrumental) 'instrumental, no vocals'].where((s) => s.isNotEmpty).join(', ');
    return {
      'prompt': description,
      'lyrics': instrumental ? '[Instrumental]' : lyrics.trim(),
      'audio_duration': duration,
      'vocal_language': instrumental ? 'unknown' : 'zh',
      'thinking': autoLyrics && !instrumental,
      if (autoLyrics && !instrumental) 'sample_query': description,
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
