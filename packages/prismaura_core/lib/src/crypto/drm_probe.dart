import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/entities.dart';

/// Detects whether the leading bytes of an MP4/fMP4 stream contain DRM
/// encryption boxes (`enca`/`encv` alongside `sinf`/`tenc`/`pssh`/`senc`/`cbcs`/`cenc`).
bool isDrmProtectedMp4Header(Uint8List bytes) {
  if (bytes.length < 24) return false;
  final hasEncEntry = _containsFourCC(bytes, 'enca') || _containsFourCC(bytes, 'encv');
  if (!hasEncEntry) return false;
  return _containsFourCC(bytes, 'sinf') ||
      _containsFourCC(bytes, 'tenc') ||
      _containsFourCC(bytes, 'pssh') ||
      _containsFourCC(bytes, 'senc') ||
      _containsFourCC(bytes, 'cbcs') ||
      _containsFourCC(bytes, 'cenc');
}

bool _containsFourCC(Uint8List bytes, String fourcc) {
  final c0 = fourcc.codeUnitAt(0);
  final c1 = fourcc.codeUnitAt(1);
  final c2 = fourcc.codeUnitAt(2);
  final c3 = fourcc.codeUnitAt(3);
  final limit = bytes.length - 4;
  for (var i = 0; i <= limit; i++) {
    if (bytes[i] == c0 &&
        bytes[i + 1] == c1 &&
        bytes[i + 2] == c2 &&
        bytes[i + 3] == c3) {
      return true;
    }
  }
  return false;
}

/// Returns `true` only for remote streams likely to be DASH/fMP4 DRM segments
/// without a ClearKey (`cek`), so standard MP3/FLAC/M4A streams incur zero
/// extra probe latency.
bool shouldProbeForDrm(MediaSource source) {
  final url = source.url.trim();
  if (!url.startsWith('http://') && !url.startsWith('https://')) return false;
  if (source.cek != null && source.cek!.trim().isNotEmpty) return false;
  final lower = url.toLowerCase();
  return lower.contains('.m4s') ||
      lower.contains('/drm/') ||
      lower.contains('bilidrm');
}

/// Performs a tiny 4 KiB Range probe to reject unsupported DRM-encrypted fMP4
/// streams BEFORE feeding them to `libmpv` (preventing harsh static noise and
/// futile decode retries).
Future<bool> probeRemoteSourceHasUnsupportedDrm(
  MediaSource source, {
  Dio? dio,
}) async {
  if (!shouldProbeForDrm(source)) return false;
  final client = dio ??
      Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 3),
        followRedirects: true,
        maxRedirects: 5,
      ));
  final ownsClient = dio == null;
  try {
    final headers = <String, dynamic>{
      ...source.effectiveHeaders,
      'Range': 'bytes=0-4095',
    };
    final resp = await client.get<List<int>>(
      source.url,
      options: Options(
        headers: headers,
        responseType: ResponseType.bytes,
        validateStatus: (code) => code != null && (code == 200 || code == 206),
      ),
    );
    final data = resp.data;
    if (data == null || data.length < 24) return false;
    final sample = data.length > 4096
        ? Uint8List.fromList(data.sublist(0, 4096))
        : Uint8List.fromList(data);
    return isDrmProtectedMp4Header(sample);
  } catch (_) {
    return false;
  } finally {
    if (ownsClient) client.close(force: true);
  }
}
