import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;
import 'package:prismaura_core/prismaura_core.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zxing2/qrcode.dart';

enum QrLoginActionKind {
  /// Directly opens the target App's confirm-login page via URL Scheme / Universal Link.
  directLaunch,

  /// Saves a clean high-res QR PNG to Photos, then opens the target App's scanner (e.g. WeChat).
  saveAndOpenScanner,

  /// Saves the QR PNG to Photos when no direct URL/scanner scheme is available.
  saveOnly,
}

class QrLoginAction {
  const QrLoginAction({
    required this.kind,
    required this.buttonLabel,
    required this.hint,
    this.launchUris = const [],
    this.scannerUri,
    this.rawPayload,
  });

  final QrLoginActionKind kind;
  final String buttonLabel;
  final String hint;
  final List<Uri> launchUris;
  final Uri? scannerUri;
  final String? rawPayload;
}

class QrActionResult {
  const QrActionResult({
    required this.success,
    required this.message,
    this.launchedApp = false,
    this.savedToGallery = false,
  });

  final bool success;
  final String message;
  final bool launchedApp;
  final bool savedToGallery;
}

/// Pure top-level QR decoder suitable for [compute] on a background isolate.
String? decodeQrFromImageBytes(Uint8List bytes) {
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    final w = decoded.width;
    final h = decoded.height;
    final pixels = Int32List(w * h);
    var offset = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final px = decoded.getPixel(x, y);
        final a = px.a.toInt();
        // Composite transparent pixels onto white so QR modules remain crisp.
        final r = a < 255 ? ((px.r.toInt() * a + 255 * (255 - a)) ~/ 255) : px.r.toInt();
        final g = a < 255 ? ((px.g.toInt() * a + 255 * (255 - a)) ~/ 255) : px.g.toInt();
        final b = a < 255 ? ((px.b.toInt() * a + 255 * (255 - a)) ~/ 255) : px.b.toInt();
        pixels[offset++] = (0xFF << 24) | (r << 16) | (g << 8) | b;
      }
    }
    final source = RGBLuminanceSource(w, h, pixels);
    final bitmap = BinaryBitmap(HybridBinarizer(source));
    final result = QRCodeReader().decode(bitmap);
    final text = result.text.trim();
    return text.isEmpty ? null : text;
  } catch (_) {
    return null;
  }
}

/// Strips optional `data:image/...;base64,` prefix and decodes base64 image bytes.
Uint8List? decodeBase64Image(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  var clean = raw.trim();
  final comma = clean.indexOf(',');
  if (clean.startsWith('data:') && comma > 0) {
    clean = clean.substring(comma + 1);
  }
  try {
    return Uint8List.fromList(base64Decode(clean));
  } catch (_) {
    return null;
  }
}

/// Extracts the raw QR text/URL from [session], decoding [session.qrImageBase64]
/// off the UI thread when the plugin only provides a PNG image (e.g. QQ ptqrshow).
Future<String?> extractQrPayload(ScanSession session) async {
  final text = session.qrText?.trim();
  if (text != null && text.isNotEmpty) return text;
  final bytes = decodeBase64Image(session.qrImageBase64);
  if (bytes == null || bytes.isEmpty) return null;
  return compute(decodeQrFromImageBytes, bytes);
}

/// Resolves the best zero-screenshot / low-friction login action for mobile.
QrLoginAction resolveQrLoginAction({
  required String platform,
  required String method,
  required String? qrPayload,
}) {
  final payload = qrPayload?.trim() ?? '';
  final lowerPayload = payload.toLowerCase();
  final lowerPlatform = platform.trim().toLowerCase();
  final lowerMethod = method.trim().toLowerCase();
  final isHttp = lowerPayload.startsWith('http://') || lowerPayload.startsWith('https://');

  final isWeChat = lowerPayload.contains('weixin.qq.com') ||
      lowerPayload.contains('wechat.com') ||
      lowerMethod == 'wx' ||
      lowerMethod == 'wechat' ||
      lowerMethod.contains('微信');
  if (isWeChat) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenScanner,
      buttonLabel: '保存二维码并打开微信扫一扫',
      hint: '微信限制外部直达确认页，点下方按钮保存原图并直接打开扫一扫，选相册第一张即可',
      scannerUri: Uri.parse('weixin://scanqrcode'),
      rawPayload: payload.isEmpty ? null : payload,
    );
  }

  if (isHttp && lowerPayload.contains('music.163.com')) {
    final encoded = Uri.encodeComponent(payload);
    return QrLoginAction(
      kind: QrLoginActionKind.directLaunch,
      buttonLabel: '打开网易云音乐确认登录',
      hint: '点击直接拉起网易云音乐确认登录，无需截图；确认后切回本应用即可',
      launchUris: [
        Uri.parse('orpheus://openurl?url=$encoded'),
        Uri.parse(payload),
      ],
      rawPayload: payload,
    );
  }

  if (isHttp && lowerPayload.contains('bilibili.com')) {
    final encoded = Uri.encodeComponent(payload);
    return QrLoginAction(
      kind: QrLoginActionKind.directLaunch,
      buttonLabel: '打开哔哩哔哩确认登录',
      hint: '点击直接拉起 B站 确认登录，无需截图；确认后切回本应用即可',
      launchUris: [
        Uri.parse('bilibili://browser?url=$encoded'),
        Uri.parse(payload),
      ],
      rawPayload: payload,
    );
  }

  final isQq = lowerPayload.contains('ptlogin2.qq.com') ||
      lowerPayload.contains('graph.qq.com') ||
      (isHttp && (lowerMethod == 'qq' || lowerPlatform.contains('qq')));
  if (isQq && isHttp) {
    final b64 = base64Encode(utf8.encode(payload));
    return QrLoginAction(
      kind: QrLoginActionKind.directLaunch,
      buttonLabel: '打开 QQ 确认登录',
      hint: '点击直接拉起手机 QQ 确认登录，确认后切回本应用即可',
      launchUris: [
        Uri.parse('mqqapi://forward/url?version=1&src_type=web&url_prefix=$b64'),
        Uri.parse(payload),
      ],
      scannerUri: Uri.parse('mqqapi://'),
      rawPayload: payload,
    );
  }

  if (isHttp) {
    return QrLoginAction(
      kind: QrLoginActionKind.directLaunch,
      buttonLabel: '打开对应 App 确认登录',
      hint: '点击尝试直接拉起对应 App 确认登录，确认后切回本应用即可',
      launchUris: [Uri.parse(payload)],
      rawPayload: payload,
    );
  }

  return QrLoginAction(
    kind: QrLoginActionKind.saveOnly,
    buttonLabel: '保存二维码到相册',
    hint: '点击保存高清二维码到相册，或在另一台设备上扫描登录',
    rawPayload: payload.isEmpty ? null : payload,
  );
}

/// Renders a crisp 600x600 white-padded PNG for [session] so gallery recognition
/// works reliably even in dark mode.
Future<Uint8List?> renderQrPngBytes(ScanSession session) async {
  final text = session.qrText?.trim();
  if (text != null && text.isNotEmpty) {
    const size = 600.0;
    const pad = 48.0;
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder, const ui.Rect.fromLTWH(0, 0, size, size));
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, size, size),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    canvas.save();
    canvas.translate(pad, pad);
    final painter = QrPainter(
      data: text,
      version: QrVersions.auto,
      gapless: true,
      eyeStyle: const QrEyeStyle(
        eyeShape: QrEyeShape.square,
        color: ui.Color(0xFF000000),
      ),
      dataModuleStyle: const QrDataModuleStyle(
        dataModuleShape: QrDataModuleShape.square,
        color: ui.Color(0xFF000000),
      ),
    );
    painter.paint(canvas, const ui.Size(size - pad * 2, size - pad * 2));
    canvas.restore();
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return byteData?.buffer.asUint8List();
  }
  return decodeBase64Image(session.qrImageBase64);
}

Future<bool> saveQrToGallery(ScanSession session) async {
  final bytes = await renderQrPngBytes(session);
  if (bytes == null || bytes.isEmpty) return false;
  var hasAccess = await Gal.hasAccess(toAlbum: false);
  if (!hasAccess) {
    hasAccess = await Gal.requestAccess(toAlbum: false);
  }
  if (!hasAccess) return false;
  final name = 'prismaura_qr_${DateTime.now().millisecondsSinceEpoch}';
  await Gal.putImageBytes(bytes, name: name);
  return true;
}

Future<QrActionResult> executeQrLoginAction(
  QrLoginAction action,
  ScanSession session,
) async {
  switch (action.kind) {
    case QrLoginActionKind.directLaunch:
      for (final uri in action.launchUris) {
        try {
          final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
          if (ok) {
            return const QrActionResult(
              success: true,
              launchedApp: true,
              message: '已拉起对应 App，确认登录后切回 PrismAura 即可',
            );
          }
        } catch (_) {}
      }
      return const QrActionResult(
        success: false,
        message: '未能直接拉起对应 App，请点下方「保存二维码」或直接扫码',
      );

    case QrLoginActionKind.saveAndOpenScanner:
      var saved = false;
      try {
        saved = await saveQrToGallery(session);
      } catch (_) {}
      var launched = false;
      if (action.scannerUri != null) {
        try {
          launched = await launchUrl(
            action.scannerUri!,
            mode: LaunchMode.externalApplication,
          );
        } catch (_) {}
      }
      if (saved && launched) {
        return const QrActionResult(
          success: true,
          savedToGallery: true,
          launchedApp: true,
          message: '二维码已存相册并打开扫一扫，选择相册第一张即可确认登录',
        );
      }
      if (saved) {
        return const QrActionResult(
          success: true,
          savedToGallery: true,
          message: '二维码已保存到相册，请打开微信扫一扫识别相册第一张',
        );
      }
      return const QrActionResult(
        success: false,
        message: '保存相册失败，请检查相册权限或直接扫码登录',
      );

    case QrLoginActionKind.saveOnly:
      try {
        final saved = await saveQrToGallery(session);
        return QrActionResult(
          success: saved,
          savedToGallery: saved,
          message: saved ? '高清二维码已保存到相册' : '保存相册失败，请检查相册权限',
        );
      } catch (_) {
        return const QrActionResult(
          success: false,
          message: '保存相册失败，请检查相册权限',
        );
      }
  }
}
