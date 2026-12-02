import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse/muse_network.dart';

void main(){
  test('routed HTTPS completes TLS before transmitting headers and verifies identity',()async{
    final dir=await Directory.systemTemp.createTemp('muse-tls-');
    addTearDown(()=>dir.delete(recursive:true));
    final cfg=File('${dir.path}/openssl.cnf');
    await cfg.writeAsString('[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN=muse.test\n[ext]\nsubjectAltName=DNS:muse.test\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,digitalSignature,keyEncipherment,keyCertSign\nextendedKeyUsage=serverAuth\n');
    final cert='${dir.path}/cert.pem',key='${dir.path}/key.pem';
    final result=await Process.run('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-days','2','-config',cfg.path,'-keyout',key,'-out',cert]);
    expect(result.exitCode,0,reason:'TLS fixture generation failed: ${result.stderr}');
    final serverContext=SecurityContext()..useCertificateChain(cert)..usePrivateKey(key);
    final trust=SecurityContext(withTrustedRoots:false)..setTrustedCertificates(cert);
    final server=await HttpServer.bindSecure(InternetAddress.loopbackIPv4,0,serverContext);
    addTearDown(()=>server.close(force:true));
    var received=0;
    server.listen((request)async{
      received++;
      expect(request.headers.value('authorization'),'Bearer synthetic-test-key');
      request.response.write('ok');await request.response.close();
    },onError:(Object _){});
    final origin=Uri.parse('https://muse.test:${server.port}/health');
    final client=HttpClient(context:trust)..connectionTimeout=const Duration(seconds:5);
    addTearDown(()=>client.close(force:true));
    client.connectionFactory=(uri,proxyHost,proxyPort)=>secureRouteConnection('127.0.0.1',server.port,uri.host,trust);
    final request=await client.getUrl(origin);
    request.headers.set('authorization','Bearer synthetic-test-key');
    final response=await request.close();
    expect(response.statusCode,200);
    await response.drain<void>();
    expect(received,1);
    final wrong=HttpClient(context:trust)..connectionTimeout=const Duration(seconds:5);
    addTearDown(()=>wrong.close(force:true));
    wrong.connectionFactory=(uri,proxyHost,proxyPort)=>secureRouteConnection('127.0.0.1',server.port,uri.host,trust);
    await expectLater(wrong.getUrl(Uri.parse('https://wrong.test:${server.port}/health')),throwsA(isA<HandshakeException>()));
    expect(received,1);
  },timeout:const Timeout(Duration(seconds:30)));
}
