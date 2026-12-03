import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

const museLanAddress='http://192.168.1.108:8001';
const museServerGeneration='mac-20261203';
const musePublicAddress='https://39.174.168.96:8443';
const _caDer='MIIBozCCAUqgAwIBAgIRAPx6bLOyQkXIfS75fpXz2DMwCgYIKoZIzj0EAwIwMDEuMCwGA1UEAxMlQ2FkZHkgTG9jYWwgQXV0aG9yaXR5IC0gMjAyNiBFQ0MgUm9vdDAeFw0yNjEyMDMwNDMwMTVaFw0zNjEwMTEwNDMwMTVaMDAxLjAsBgNVBAMTJUNhZGR5IExvY2FsIEF1dGhvcml0eSAtIDIwMjYgRUNDIFJvb3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAARPHo+3Yx3EoQuiEbuVZod/LBHiHi/mgIscH8NsObMWl4QwVlczmrDzAQVw06c/7fgOc7O/BS5TE+8my/8zz1tXo0UwQzAOBgNVHQ8BAf8EBAMCAQYwEgYDVR0TAQH/BAgwBgEB/wIBATAdBgNVHQ4EFgQU7b4UFg5yFOkYhzP6Bph+J31ZgEIwCgYIKoZIzj0EAwIDRwAwRAIgcoxpaQ/3N4TSJUqb1NtwgwDH+iTCw4F3gp95BtLlPD4CIB3WxhNlgxA0yLT74K8jmzAYJ/Fa5Qa3qpK+kmI4DPSs';
// Public CA only. SHA256 C4:8D:E3:06:33:77:9C:9A:A5:A8:91:EA:EE:64:71:81:26:73:03:E7:20:AA:70:30:29:18:A5:54:A4:33:29:EE.
bool isMusePublic(Uri uri)=>uri.scheme=='https'&&uri.host=='39.174.168.96'&&uri.port==8443;
bool isMuseLan(Uri uri)=>uri.scheme=='http'&&uri.host=='192.168.1.108'&&uri.port==8001;
bool isLegacyMuseLan(Uri uri)=>uri.scheme=='http'&&uri.host=='192.168.1.102'&&uri.port==8001;

// Public address stayed the same, but the old Windows server's task database
// was not migrated. Never retry an old intent on the replacement Mac.
bool isLegacyWindowsJob(Map<String,dynamic> job){
  if(job['server_generation']==museServerGeneration)return false;
  final uri=Uri.tryParse(job['server']?.toString()??'');
  return uri!=null&&(isMusePublic(uri)||isLegacyMuseLan(uri));
}
String migrateMuseLanAddress(String address){
  final uri=Uri.tryParse(address);
  return uri!=null&&isLegacyMuseLan(uri)?museLanAddress:address;
}
bool isPrivateHost(String host){
  final p=host.split('.').map(int.tryParse).toList();
  return p.length==4&&p.every((x)=>x!=null&&x>=0&&x<=255)&&
    (p[0]==10||(p[0]==192&&p[1]==168)||(p[0]==172&&p[1]!>=16&&p[1]!<=31));
}
// Current Dart BoringSSL parses PEM, then PKCS12, not raw DER.
String get museRootPem=>[
  '-----BEGIN CERTIFICATE-----',
  for(var i=0;i<_caDer.length;i+=64)
    _caDer.substring(i,i+64<_caDer.length?i+64:_caDer.length),
  '-----END CERTIFICATE-----','',
].join('\n');

SecurityContext museTrustContext(){
  try{
    return SecurityContext(withTrustedRoots:false)
      ..setTrustedCertificatesBytes(utf8.encode(museRootPem));
  } on TlsException {
    // Older Apple Dart implementations documented a single DER certificate.
    // Retry the identical public CA in DER only on iOS, never accept untrusted peers.
    if(!Platform.isIOS)rethrow;
    return SecurityContext(withTrustedRoots:false)
      ..setTrustedCertificatesBytes(base64Decode(_caDer));
  }
}

// A custom HttpClient connectionFactory owns TLS as well as TCP.
// Never hand an unencrypted socket to an HTTPS request.
Future<ConnectionTask<Socket>> secureRouteConnection(String host,int port,String identity,SecurityContext trust) async {
  final tcp=await Socket.startConnect(host,port);
  Socket? raw;
  SecureSocket? tls;
  bool cancelled=false;
  void cancel(){
    cancelled=true;
    tcp.cancel();
    tls?.destroy();
    raw?.destroy();
  }
  final socket=tcp.socket.then<Socket>((connected) async{
    raw=connected;
    if(cancelled){connected.destroy();throw const SocketException('Connection cancelled');}
    try {
      tls=await SecureSocket.secure(connected,host:identity,context:trust,supportedProtocols:['http/1.1']);
      if(cancelled){tls!.destroy();throw const SocketException('Connection cancelled');}
      return tls!;
    }catch(_){connected.destroy();rethrow;}
  });
  return ConnectionTask.fromSocket<Socket>(socket,cancel);
}

http.Client museClient(Uri origin,{String? lanHost,void Function(String)? onRoute}){
  if(!isMusePublic(origin)){
    final c=HttpClient()..connectionTimeout=const Duration(seconds:8);
    return IOClient(c);
  }
  http.Client create({String? directHost}){
    // Only this HTTPS origin trusts the uploaded CA, never other hosts or the OS trust store.
    final trust=museTrustContext();
    final c=HttpClient(context:trust)..connectionTimeout=Duration(seconds:directHost==null?8:3)..findProxy=((_)=>'DIRECT');
    if(directHost!=null){
      c.connectionFactory=(uri,proxyHost,proxyPort){
        if(uri.origin!=origin.origin||proxyHost!=null)throw const FormatException('不允许跨服务器连接');
        return secureRouteConnection(directHost,origin.port,origin.host,trust);
      };
    }
    return IOClient(c);
  }
  return MuseRouteClient(origin:origin,publicClient:()=>create(),lanClient:lanHost!=null&&isPrivateHost(lanHost)?()=>create(directHost:lanHost):null,onRoute:onRoute);
}

// Both routes use the same original HTTPS URI and hostname/IP validation.
// The local route changes only the socket destination, not the HTTP Host or TLS identity.
class MuseRouteClient extends http.BaseClient{
  final Uri origin;
  final http.Client Function() publicClient;
  final http.Client Function()? lanClient;
  final void Function(String)? onRoute;
  http.Client? _public,_lan;
  bool _closed=false,_preferLan=true;
  DateTime? _lastLanFailure;
  MuseRouteClient({required this.origin,required this.publicClient,this.lanClient,this.onRoute});
  bool _retryable(http.Request req){
    if(req.method=='GET')return true;
    if(req.method!='POST')return false;
    if(req.url.path=='/query_result'||req.url.path=='/v1/muse/cancel')return true;
    if(req.url.path!='/release_task'&&req.url.path!='/v1/muse/lyrics_task')return false;
    try{
      final body=jsonDecode(req.body);
      final id=body is Map?body['client_request_id']:null;
      return id is String&&RegExp(r'^[a-f0-9]{48}$').hasMatch(id);
    }catch(_){return false;}
  }
  bool _transport(Object e)=>e is http.ClientException||e is IOException||e is TimeoutException;
  Future<http.StreamedResponse> _send(http.Request req,bool lan)async{
    if(_closed)throw http.ClientException('Connection closed',req.url);
    final c=lan?(_lan??=lanClient!()):(_public??=publicClient());
    final copy=http.Request(req.method,req.url)
      ..headers.addAll(req.headers)..bodyBytes=req.bodyBytes..followRedirects=false;
    final future=c.send(copy);
    final response=lan?await future.timeout(const Duration(seconds:4)):await future;
    if(response.statusCode>=200&&response.statusCode<300){onRoute?.call(lan?'lan':'public');}
    return response;
  }
  void _drop(bool lan){
    if(lan){_lan?.close();_lan=null;_lastLanFailure=DateTime.now();_preferLan=false;}
    else{_public?.close();_public=null;}
  }
  @override Future<http.StreamedResponse> send(http.BaseRequest request)async{
    if(_closed)throw http.ClientException('Connection closed',request.url);
    if(request is! http.Request||request.url.origin!=origin.origin)throw const FormatException('不允许跨服务器请求');
    final local=lanClient!=null&&(_preferLan||_lastLanFailure==null||DateTime.now().difference(_lastLanFailure!)>const Duration(seconds:60));
    try{
      final response=await _send(request,local);
      if(local)_preferLan=true;
      return response;
    }catch(e){
      if(!_transport(e))rethrow;
      _drop(local);
      if(lanClient==null||!_retryable(request)||_closed)rethrow;
      try{
        final response=await _send(request,!local);
        if(!local)_preferLan=true;
        return response;
      }catch(second){
        if(_transport(second))_drop(!local);
        rethrow;
      }
    }
  }
  @override void close(){_closed=true;_lan?.close();_public?.close();super.close();}
}
