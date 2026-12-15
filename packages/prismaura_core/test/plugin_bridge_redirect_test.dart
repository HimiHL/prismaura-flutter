import 'dart:io';

import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  group('DioPluginHostBridge redirect Set-Cookie preservation', () {
    late HttpServer server;
    String? hop2ReceivedCookie;

    setUp(() async {
      hop2ReceivedCookie = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/check_sig') {
          req.response.statusCode = 302;
          req.response.headers.add(
            HttpHeaders.setCookieHeader,
            'p_skey=secret_pskey_123; Path=/',
          );
          req.response.headers.add(
            HttpHeaders.setCookieHeader,
            'uin=o12345678; Path=/',
          );
          req.response.headers.set(HttpHeaders.locationHeader, '/oauth_done?code=qq_ok');
          await req.response.close();
          return;
        }
        if (req.uri.path == '/oauth_done') {
          hop2ReceivedCookie = req.headers.value(HttpHeaders.cookieHeader);
          req.response.statusCode = 200;
          req.response.headers.add(
            HttpHeaders.setCookieHeader,
            'qm_keyst=final_keyst_999; Path=/',
          );
          req.response.write('ok');
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('captures 302 Set-Cookie, forwards it to redirect target, and returns all Set-Cookies', () async {
      final bridge = DioPluginHostBridge();
      final base = 'http://127.0.0.1:${server.port}';

      final res = await bridge.executeHttp(
        'qq_plugin',
        BridgeHttpRequest(
          id: 'req_1',
          url: '$base/check_sig',
          method: 'GET',
          followRedirects: true,
        ),
        allowCookies: true,
      );

      expect(res.ok, isTrue);
      expect(res.status, 200);
      expect(res.url, '$base/oauth_done?code=qq_ok');
      expect(res.body, 'ok');

      // Intermediate 302 cookies must have been forwarded to hop 2!
      expect(hop2ReceivedCookie, isNotNull);
      expect(hop2ReceivedCookie, contains('p_skey=secret_pskey_123'));
      expect(hop2ReceivedCookie, contains('uin=o12345678'));

      // CookieStore must contain BOTH intermediate 302 cookies AND final 200 cookie!
      final stored = bridge.cookieStore.getCookies('qq_plugin', '$base/oauth_done');
      expect(stored['p_skey']?['value'], 'secret_pskey_123');
      expect(stored['uin']?['value'], 'o12345678');
      expect(stored['qm_keyst']?['value'], 'final_keyst_999');

      // Returned response headers must include all Set-Cookies from the redirect chain!
      final returnedSetCookies = res.headers['set-cookie'] as List<dynamic>;
      expect(returnedSetCookies.length, 3);
    });
  });
}
