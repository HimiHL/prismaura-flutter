import 'dart:convert';

import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  group('MemoryPluginCookieStore persistence & sync', () {
    test('exports and imports cookies across store instances', () {
      final changed = <String>[];
      final storeA = MemoryPluginCookieStore(onChanged: changed.add);
      storeA.setFromResponse(
        'netease',
        'https://music.163.com/weapi/login',
        'MUSIC_U=secret_token_123; Domain=.music.163.com; Path=/',
      );
      expect(changed, ['netease']);

      final encoded = jsonEncode(storeA.exportAll());
      final storeB = MemoryPluginCookieStore();
      storeB.importAll(jsonDecode(encoded) as Map<String, dynamic>);

      expect(
        storeB.buildCookieHeader('netease', 'https://interface.music.163.com/api'),
        'MUSIC_U=secret_token_123',
      );
    });

    test('replacePlugin syncs updates without firing recursive callbacks', () {
      final changed = <String>[];
      final store = MemoryPluginCookieStore(onChanged: changed.add);
      store.replacePlugin('qq', {
        'qq.com': {
          'qm_keyst': {
            'name': 'qm_keyst',
            'value': 'Q_H_L_123',
            'domain': 'qq.com',
            'path': '/',
          },
        },
      });
      expect(changed, isEmpty);
      expect(
        store.buildCookieHeader('qq', 'https://u.y.qq.com/cgi-bin/musicu.fcg'),
        'qm_keyst=Q_H_L_123',
      );

      store.replacePlugin('qq', null);
      expect(
        store.buildCookieHeader('qq', 'https://u.y.qq.com/cgi-bin/musicu.fcg'),
        isEmpty,
      );
    });

    test('Max-Age=0 deletes expired cookie and emits change', () {
      final changed = <String>[];
      final store = MemoryPluginCookieStore(onChanged: changed.add);
      store.setFromResponse(
        'bili',
        'https://api.bilibili.com/login',
        'SESSDATA=abc123; Domain=.bilibili.com; Path=/',
      );
      changed.clear();

      store.setFromResponse(
        'bili',
        'https://api.bilibili.com/logout',
        'SESSDATA=; Domain=.bilibili.com; Path=/; Max-Age=0',
      );
      expect(changed, ['bili']);
      expect(
        store.buildCookieHeader('bili', 'https://api.bilibili.com/x/web-interface/nav'),
        isEmpty,
      );
    });
  });
}
