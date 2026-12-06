import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:prismaura_mobile/services/mobile_qr_launcher.dart';
import 'package:qr_flutter/qr_flutter.dart';

Uint8List _generateTestQrPng(String data) {
  final qr = QrCode.fromData(
    data: data,
    errorCorrectLevel: QrErrorCorrectLevel.M,
  );
  final qrImage = QrImage(qr);
  const scale = 6;
  const pad = 24;
  final size = qrImage.moduleCount * scale + pad * 2;
  final canvas = img.Image(width: size, height: size);
  img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
  for (var y = 0; y < qrImage.moduleCount; y++) {
    for (var x = 0; x < qrImage.moduleCount; x++) {
      if (qrImage.isDark(y, x)) {
        img.fillRect(
          canvas,
          x1: pad + x * scale,
          y1: pad + y * scale,
          x2: pad + (x + 1) * scale - 1,
          y2: pad + (y + 1) * scale - 1,
          color: img.ColorRgb8(0, 0, 0),
        );
      }
    }
  }
  return Uint8List.fromList(img.encodePng(canvas));
}

void main() {
  test('resolveQrLoginAction maps NetEase URL to orpheus:// + universal link', () {
    const url = 'https://music.163.com/login?codekey=abc-123';
    final action = resolveQrLoginAction(
      platform: '网易云音乐',
      method: '',
      qrPayload: url,
    );
    expect(action.kind, QrLoginActionKind.directLaunch);
    expect(action.launchUris.length, 2);
    expect(
      action.launchUris.first.toString(),
      'orpheus://openurl?url=${Uri.encodeComponent(url)}',
    );
    expect(action.launchUris.last.toString(), url);
  });

  test('resolveQrLoginAction maps Bilibili URL to bilibili://browser', () {
    const url = 'https://passport.bilibili.com/h5-app/passport/login/scan?qrcode_key=xyz';
    final action = resolveQrLoginAction(
      platform: 'Bilibili',
      method: '',
      qrPayload: url,
    );
    expect(action.kind, QrLoginActionKind.directLaunch);
    expect(
      action.launchUris.first.toString(),
      'bilibili://browser?url=${Uri.encodeComponent(url)}',
    );
  });

  test('resolveQrLoginAction maps QQ ptlogin2 URL to mqqapi://forward/url', () {
    const url = 'https://ssl.ptlogin2.qq.com/jump?u1=https%3A%2F%2Fy.qq.com';
    final action = resolveQrLoginAction(
      platform: 'QQ音乐',
      method: 'qq',
      qrPayload: url,
    );
    expect(action.kind, QrLoginActionKind.directLaunch);
    expect(
      action.launchUris.first.toString(),
      'mqqapi://forward/url?version=1&src_type=web&url_prefix=${base64Encode(utf8.encode(url))}',
    );
  });

  test('resolveQrLoginAction maps WeChat login to saveAndOpenScanner', () {
    final action = resolveQrLoginAction(
      platform: 'QQ音乐',
      method: 'wx',
      qrPayload: 'https://open.weixin.qq.com/connect/confirm?uuid=test123',
    );
    expect(action.kind, QrLoginActionKind.saveAndOpenScanner);
    expect(action.scannerUri.toString(), 'weixin://scanqrcode');
  });

  test('decodeQrFromImageBytes decodes generated PNG QR back to original URL', () {
    const url = 'https://ssl.ptlogin2.qq.com/jump?u1=https%3A%2F%2Fy.qq.com&token=42';
    final png = _generateTestQrPng(url);
    final decoded = decodeQrFromImageBytes(png);
    expect(decoded, url);
  });
}
