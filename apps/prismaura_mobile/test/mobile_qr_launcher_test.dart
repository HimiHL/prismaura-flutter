import 'package:flutter_test/flutter_test.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:prismaura_mobile/services/mobile_qr_launcher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('WeChat login maps to saveAndOpenScanner with weixin://scanqrcode', () {
    final action = resolveQrLoginAction(
      platform: 'QQ音乐',
      method: 'wx',
      methodName: '微信扫码',
    );
    expect(action.kind, QrLoginActionKind.saveAndOpenScanner);
    expect(action.targetAppName, '微信');
    expect(action.launchUris.first.toString(), 'weixin://scanqrcode');
  });

  test('QQ login maps to saveAndOpenScanner with mqqapi scan_qrcode', () {
    final action = resolveQrLoginAction(
      platform: 'QQ音乐',
      method: 'qq',
      methodName: 'QQ扫码',
    );
    expect(action.kind, QrLoginActionKind.saveAndOpenScanner);
    expect(action.targetAppName, 'QQ');
    expect(
      action.launchUris.first.toString(),
      'mqqapi://qrcode/scan_qrcode?version=1&src_type=app',
    );
  });

  test('Bilibili login maps to saveAndOpenScanner with bilibili://qrcode', () {
    final action = resolveQrLoginAction(
      platform: 'Bilibili',
      method: '',
    );
    expect(action.kind, QrLoginActionKind.saveAndOpenScanner);
    expect(action.launchUris.first.toString(), 'bilibili://qrcode');
  });

  test('NetEase login maps to saveAndOpenScanner with orpheus://scan', () {
    final action = resolveQrLoginAction(
      platform: '网易云音乐',
      method: '',
      qrText: 'https://music.163.com/login?codekey=abc-123',
    );
    expect(action.kind, QrLoginActionKind.saveAndOpenScanner);
    expect(action.targetAppName, '网易云音乐');
    expect(action.launchUris.first.toString(), 'orpheus://scan');
    expect(action.launchUris.map((u) => u.toString()), contains('orpheus://'));
  });

  test('Kugou / Kuwo / Qishui map to saveAndOpenApp with native schemes', () {
    expect(
      resolveQrLoginAction(platform: '酷狗音乐', method: '').launchUris.first.toString(),
      'kugouurl://',
    );
    expect(
      resolveQrLoginAction(platform: '酷我音乐', method: '').launchUris.first.toString(),
      'com.kuwo.kwmusic.kwmusicforkwsing://',
    );
    expect(
      resolveQrLoginAction(platform: '汽水音乐', method: '').launchUris.first.toString(),
      'qswyy://',
    );
  });

  test('renderQrCardPngBytes renders a valid styled PNG card from qrText', () async {
    const session = ScanSession(
      session: 's1',
      qrText: 'https://music.163.com/login?codekey=demo-card-123',
    );
    final png = await renderQrCardPngBytes(
      session: session,
      platform: '网易云音乐',
      footerHint: '打开网易云音乐扫一扫 · 从相册选取此卡片登录',
    );
    expect(png, isNotNull);
    expect(png!.length, greaterThan(5000));
    // Verify PNG magic signature: 89 50 4E 47 0D 0A 1A 0A
    expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  });
}
