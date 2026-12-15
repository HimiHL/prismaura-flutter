import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:gal/gal.dart';
import 'package:prismaura_core/prismaura_core.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

enum QrLoginActionKind {
  /// Saves the styled QR card to Photos and opens the target App's scanner directly.
  saveAndOpenScanner,

  /// Saves the styled QR card to Photos and switches directly to the target App.
  saveAndOpenApp,

  /// Saves the styled QR card to Photos when no known App Scheme matches.
  saveOnly,
}

class QrLoginAction {
  const QrLoginAction({
    required this.kind,
    required this.targetAppName,
    required this.buttonLabel,
    required this.hint,
    required this.cardFooterHint,
    this.launchUris = const [],
  });

  final QrLoginActionKind kind;
  final String targetAppName;
  final String buttonLabel;
  final String hint;
  final String cardFooterHint;
  final List<Uri> launchUris;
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

/// Resolves the best one-tap "save styled QR card + open scanner/app" action
/// using [method], [platform], and optional [qrText] (works even when the plugin
/// only returns `qrImageBase64`).
QrLoginAction resolveQrLoginAction({
  required String platform,
  required String method,
  String? methodName,
  String? qrText,
}) {
  final lowerPlatform = platform.trim().toLowerCase();
  final lowerMethod = method.trim().toLowerCase();
  final lowerMethodName = (methodName ?? '').trim().toLowerCase();
  final lowerQr = (qrText ?? '').trim().toLowerCase();

  final isWeChat = lowerMethod == 'wx' ||
      lowerMethod == 'wechat' ||
      lowerMethod.contains('weixin') ||
      lowerMethod.contains('微信') ||
      lowerMethodName.contains('微信') ||
      lowerQr.contains('weixin.qq.com') ||
      lowerQr.contains('wechat.com');
  if (isWeChat) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenScanner,
      targetAppName: '微信',
      buttonLabel: '保存并打开微信扫一扫',
      hint: '点击保存二维码卡片并直达微信扫一扫，选相册第 1 张确认后切回即可',
      cardFooterHint: '打开微信扫一扫 · 从相册选取此卡片登录',
      launchUris: [
        Uri.parse('weixin://scanqrcode'),
        Uri.parse('weixin://dl/scan'),
        Uri.parse('weixin://'),
      ],
    );
  }

  final isQq = lowerMethod == 'qq' ||
      lowerMethod.contains('qq') ||
      lowerMethodName.contains('qq') ||
      lowerQr.contains('ptlogin2.qq.com') ||
      lowerQr.contains('graph.qq.com');
  if (isQq) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenScanner,
      targetAppName: 'QQ',
      buttonLabel: '保存并打开 QQ 扫一扫',
      hint: '点击保存二维码卡片并直达 QQ 扫一扫，选相册第 1 张确认后切回即可',
      cardFooterHint: '打开 QQ 扫一扫 · 从相册选取此卡片登录',
      launchUris: [
        Uri.parse('mqqapi://qrcode/scan_qrcode?version=1&src_type=app'),
        Uri.parse('mqqapi://'),
        Uri.parse('mqq://'),
      ],
    );
  }

  final isBilibili = lowerPlatform.contains('bili') ||
      lowerPlatform.contains('b站') ||
      lowerPlatform.contains('哔哩') ||
      lowerQr.contains('bilibili.com');
  if (isBilibili) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenScanner,
      targetAppName: '哔哩哔哩',
      buttonLabel: '保存并打开 B站扫一扫',
      hint: '点击保存二维码卡片并直达 B站扫一扫，选相册第 1 张确认后切回即可',
      cardFooterHint: '打开哔哩哔哩扫一扫 · 从相册选取此卡片登录',
      launchUris: [
        Uri.parse('bilibili://qrcode'),
        Uri.parse('bilibili://'),
      ],
    );
  }

  final isNetEase = lowerPlatform == 'wy' ||
      lowerPlatform.contains('netease') ||
      lowerPlatform.contains('163') ||
      lowerPlatform.contains('网易') ||
      lowerQr.contains('music.163.com');
  if (isNetEase) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenScanner,
      targetAppName: '网易云音乐',
      buttonLabel: '保存并打开网易云扫一扫',
      hint: '点击保存二维码卡片并直达网易云扫一扫，选相册第 1 张确认后切回即可',
      cardFooterHint: '打开网易云音乐扫一扫 · 从相册选取此卡片登录',
      launchUris: [
        Uri.parse('orpheus://scan'),
        Uri.parse('orpheus://'),
        Uri.parse('orpheuswidget://'),
      ],
    );
  }

  final isKugou = lowerPlatform == 'kg' ||
      lowerPlatform.contains('kugou') ||
      lowerPlatform.contains('酷狗');
  if (isKugou) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenApp,
      targetAppName: '酷狗音乐',
      buttonLabel: '保存并打开酷狗音乐',
      hint: '点击保存二维码卡片并切到酷狗音乐，使用扫一扫选相册第 1 张即可',
      cardFooterHint: '打开酷狗音乐扫一扫 · 从相册选取此卡片登录',
      launchUris: [
        Uri.parse('kugouURL://'),
        Uri.parse('kugou://'),
      ],
    );
  }

  final isKuwo = lowerPlatform == 'kw' ||
      lowerPlatform.contains('kuwo') ||
      lowerPlatform.contains('酷我');
  if (isKuwo) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenApp,
      targetAppName: '酷我音乐',
      buttonLabel: '保存并打开酷我音乐',
      hint: '点击保存二维码卡片并切到酷我音乐，使用扫一扫选相册第 1 张即可',
      cardFooterHint: '打开酷我音乐扫一扫 · 从相册选取此卡片登录',
      launchUris: [
        Uri.parse('com.kuwo.kwmusic.kwmusicForKwsing://'),
        Uri.parse('kuwo://'),
      ],
    );
  }

  final isQishui = lowerPlatform.contains('qishui') ||
      lowerPlatform.contains('汽水') ||
      lowerPlatform.contains('luna');
  if (isQishui) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenApp,
      targetAppName: '汽水音乐',
      buttonLabel: '保存并打开汽水音乐',
      hint: '点击保存二维码卡片并切到汽水音乐，使用扫一扫选相册第 1 张即可',
      cardFooterHint: '打开汽水音乐扫一扫 · 从相册选取此卡片登录',
      launchUris: [Uri.parse('qswyy://')],
    );
  }

  final isQqMusic = lowerPlatform == 'qq' ||
      lowerPlatform == 'tx' ||
      lowerPlatform.contains('qq');
  if (isQqMusic) {
    return QrLoginAction(
      kind: QrLoginActionKind.saveAndOpenApp,
      targetAppName: 'QQ音乐',
      buttonLabel: '保存并打开 QQ 音乐',
      hint: '点击保存二维码卡片并切到 QQ 音乐，使用扫一扫选相册第 1 张即可',
      cardFooterHint: '打开 QQ 音乐扫一扫 · 从相册选取此卡片登录',
      launchUris: [Uri.parse('qqmusic://')],
    );
  }

  return QrLoginAction(
    kind: QrLoginActionKind.saveOnly,
    targetAppName: platform,
    buttonLabel: '保存二维码卡片到相册',
    hint: '点击保存二维码卡片到相册，再在对应 App 中扫码识别登录',
    cardFooterHint: '打开 $platform 扫一扫 · 从相册选取此卡片登录',
  );
}

/// Renders a polished, Apple/PrismAura-style 720x920 login QR card PNG so the
/// image saved to Photos looks clean and scans instantaneously in any App.
Future<Uint8List?> renderQrCardPngBytes({
  required ScanSession session,
  required String platform,
  required String footerHint,
  String? methodLabel,
}) async {
  final qrText = session.qrText?.trim();
  final hasText = qrText != null && qrText.isNotEmpty;
  ui.Image? decodedQrImage;
  if (!hasText) {
    final rawBytes = decodeBase64Image(session.qrImageBase64);
    if (rawBytes == null || rawBytes.isEmpty) return null;
    final codec = await ui.instantiateImageCodec(rawBytes);
    final frame = await codec.getNextFrame();
    decodedQrImage = frame.image;
    codec.dispose();
  }

  const double width = 720;
  const double height = 920;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, width, height));

  try {
    // 1. Soft warm light backdrop
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, width, height),
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          const Offset(width, height),
          const [Color(0xFFF6F5F2), Color(0xFFEFEEF2)],
        ),
    );
    // Subtle champagne-gold ambient glow at top
    canvas.drawCircle(
      const Offset(width * 0.5, 90),
      320,
      Paint()
        ..shader = ui.Gradient.radial(
          const Offset(width * 0.5, 90),
          320,
          const [Color(0x24C69749), Color(0x00C69749)],
        ),
    );

    // 2. Elevated white rounded card
    const cardRect = Rect.fromLTWH(56, 68, width - 112, height - 168);
    final cardRRect = RRect.fromRectAndRadius(cardRect, const Radius.circular(36));
    canvas.drawRRect(
      cardRRect.shift(const Offset(0, 14)),
      Paint()
        ..color = const Color(0x14000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 24),
    );
    canvas.drawRRect(cardRRect, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawRRect(
      cardRRect,
      Paint()
        ..color = const Color(0x12000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    // 3. Top brand pill ("PRISMAURA")
    const pillRect = Rect.fromLTWH((width - 156) / 2, 110, 156, 36);
    canvas.drawRRect(
      RRect.fromRectAndRadius(pillRect, const Radius.circular(18)),
      Paint()..color = const Color(0x1AC69749),
    );
    _paintCenteredText(
      canvas,
      text: 'PRISMAURA',
      y: 118,
      maxWidth: width,
      style: const TextStyle(
        color: Color(0xFF8C6220),
        fontSize: 15,
        fontWeight: FontWeight.w700,
        letterSpacing: 2.2,
      ),
    );

    // 4. Platform & method title
    final title = (methodLabel != null && methodLabel.trim().isNotEmpty)
        ? '$platform · $methodLabel'
        : '$platform 扫码登录';
    _paintCenteredText(
      canvas,
      text: title,
      y: 164,
      maxWidth: cardRect.width - 64,
      style: const TextStyle(
        color: Color(0xFF1D1D1F),
        fontSize: 30,
        fontWeight: FontWeight.w700,
      ),
    );

    // 5. Crisp QR container with generous white quiet zone for instant scanning
    const double qrFrameSize = 468;
    const double qrFrameLeft = (width - qrFrameSize) / 2;
    const double qrFrameTop = 232;
    const qrFrameRect =
        Rect.fromLTWH(qrFrameLeft, qrFrameTop, qrFrameSize, qrFrameSize);
    final qrFrameRRect =
        RRect.fromRectAndRadius(qrFrameRect, const Radius.circular(24));
    canvas.drawRRect(qrFrameRRect, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawRRect(
      qrFrameRRect,
      Paint()
        ..color = const Color(0x16000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    const double quietZone = 34;
    const double qrDrawSize = qrFrameSize - quietZone * 2;
    const qrDrawRect = Rect.fromLTWH(
      qrFrameLeft + quietZone,
      qrFrameTop + quietZone,
      qrDrawSize,
      qrDrawSize,
    );

    if (hasText) {
      canvas.save();
      canvas.translate(qrDrawRect.left, qrDrawRect.top);
      final painter = QrPainter(
        data: qrText,
        version: QrVersions.auto,
        gapless: true,
        eyeStyle: const QrEyeStyle(
          eyeShape: QrEyeShape.square,
          color: Color(0xFF111111),
        ),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Color(0xFF111111),
        ),
      );
      painter.paint(canvas, const Size(qrDrawSize, qrDrawSize));
      canvas.restore();
    } else if (decodedQrImage != null) {
      final src = Rect.fromLTWH(
        0,
        0,
        decodedQrImage.width.toDouble(),
        decodedQrImage.height.toDouble(),
      );
      canvas.drawImageRect(
        decodedQrImage,
        src,
        qrDrawRect,
        Paint()..filterQuality = FilterQuality.none,
      );
    }

    // 6. Guidance caption inside card
    _paintCenteredText(
      canvas,
      text: footerHint,
      y: 734,
      maxWidth: cardRect.width - 72,
      style: const TextStyle(
        color: Color(0xFF55555A),
        fontSize: 20,
        fontWeight: FontWeight.w500,
      ),
    );

    // 7. Subtle footer outside card
    _paintCenteredText(
      canvas,
      text: 'PrismAura · Pure Lossless Music',
      y: 850,
      maxWidth: width - 80,
      style: const TextStyle(
        color: Color(0xFF8E8E93),
        fontSize: 16,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.4,
      ),
    );

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(width.toInt(), height.toInt());
    final byteData = await rendered.toByteData(format: ui.ImageByteFormat.png);
    rendered.dispose();
    return byteData?.buffer.asUint8List();
  } finally {
    decodedQrImage?.dispose();
  }
}

void _paintCenteredText(
  Canvas canvas, {
  required String text,
  required double y,
  required double maxWidth,
  required TextStyle style,
}) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
    maxLines: 2,
    ellipsis: '…',
  )..layout(maxWidth: maxWidth);
  tp.paint(canvas, Offset((720 - tp.width) / 2, y));
}

Future<bool> saveQrCardToGallery({
  required ScanSession session,
  required String platform,
  required String footerHint,
  String? methodLabel,
}) async {
  final bytes = await renderQrCardPngBytes(
    session: session,
    platform: platform,
    footerHint: footerHint,
    methodLabel: methodLabel,
  );
  if (bytes == null || bytes.isEmpty) return false;
  var hasAccess = await Gal.hasAccess(toAlbum: false);
  if (!hasAccess) {
    hasAccess = await Gal.requestAccess(toAlbum: false);
  }
  if (!hasAccess) return false;
  final name = 'prismaura_login_${DateTime.now().millisecondsSinceEpoch}';
  await Gal.putImageBytes(bytes, name: name);
  return true;
}

Future<QrActionResult> executeQrLoginAction({
  required QrLoginAction action,
  required ScanSession session,
  required String platform,
  String? methodLabel,
}) async {
  var saved = false;
  try {
    saved = await saveQrCardToGallery(
      session: session,
      platform: platform,
      footerHint: action.cardFooterHint,
      methodLabel: methodLabel,
    );
  } catch (_) {}

  if (!saved) {
    return const QrActionResult(
      success: false,
      message: '保存相册失败，请检查相册权限后重试',
    );
  }

  if (action.kind == QrLoginActionKind.saveOnly || action.launchUris.isEmpty) {
    return const QrActionResult(
      success: true,
      savedToGallery: true,
      message: '二维码卡片已保存到相册',
    );
  }

  // Give iOS/Android media gallery a brief window to index the newly saved QR
  // card as the #1 newest photo before switching into QQ/WeChat/NetEase scanner.
  await Future<void>.delayed(const Duration(milliseconds: 250));

  for (final uri in action.launchUris) {
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (ok) {
        final msg = action.kind == QrLoginActionKind.saveAndOpenScanner
            ? '卡片已存相册并打开${action.targetAppName}扫一扫，选相册第 1 张即可'
            : '卡片已存相册并打开${action.targetAppName}，点扫一扫选相册第 1 张即可';
        return QrActionResult(
          success: true,
          savedToGallery: true,
          launchedApp: true,
          message: msg,
        );
      }
    } catch (_) {}
  }

  return QrActionResult(
    success: true,
    savedToGallery: true,
    message: '二维码卡片已存相册，请手动打开${action.targetAppName}扫一扫识别',
  );
}
