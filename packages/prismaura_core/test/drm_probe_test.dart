import 'dart:convert';
import 'dart:typed_data';

import 'package:prismaura_core/prismaura_core.dart';
import 'package:test/test.dart';

void main() {
  test('isDrmProtectedMp4Header detects enca + cbcs/sinf/pssh DRM headers', () {
    final drmHeader = Uint8List.fromList(
      latin1.encode('\x00\x00\x00\x24ftypisommoovenca____sinf____schmcbcs____pssh'),
    );
    expect(isDrmProtectedMp4Header(drmHeader), isTrue);

    final plainMp4 = Uint8List.fromList(
      latin1.encode('\x00\x00\x00\x24ftypisommoovmp4a____moof____mdat____123456'),
    );
    expect(isDrmProtectedMp4Header(plainMp4), isFalse);

    final plainFlac = Uint8List.fromList(
      latin1.encode('fLaC\x00\x00\x00\x22____________________________'),
    );
    expect(isDrmProtectedMp4Header(plainFlac), isFalse);
  });

  test('shouldProbeForDrm targets only keyless .m4s / /drm/ remote streams', () {
    expect(
      shouldProbeForDrm(const MediaSource(
        url: 'https://cdn.bilivideo.com/aod/drm/foo-128k.m4s?token=1',
      )),
      isTrue,
    );
    expect(
      shouldProbeForDrm(const MediaSource(
        url: 'https://cdn.bilivideo.com/aod/drm/foo-128k.m4s?token=1',
        cek: '0123456789abcdef0123456789abcdef',
      )),
      isFalse,
    );
    expect(
      shouldProbeForDrm(const MediaSource(
        url: 'https://cdn.example.com/song.flac',
      )),
      isFalse,
    );
  });

  test('friendlySourceLabel localizes English platform IDs to Chinese', () {
    expect(PluginMeta.friendlySourceLabel('missevan'), '猫耳FM');
    expect(PluginMeta.friendlySourceLabel('maoerfm'), '猫耳FM');
    expect(PluginMeta.friendlySourceLabel('lrts'), '懒人听书');
    expect(PluginMeta.friendlySourceLabel('qingting'), '蜻蜓FM');
    expect(PluginMeta.friendlySourceLabel('fanqie-audio'), '番茄畅听·有声书');
    expect(PluginMeta.friendlySourceLabel('网易云音乐'), '网易云');
    expect(PluginMeta.friendlySourceLabel('tx'), 'QQ');
  });
}
