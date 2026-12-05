import 'dart:convert';
import 'dart:typed_data';

/// Normalizes a 16-byte CENC ClearKey (`cek`) provided as 32-char hex,
/// Base64, or Base64URL per PLUGIN_API §3.3.
class CencKey {
  static final RegExp _hexKey = RegExp(r'^[a-fA-F0-9]{32}$');
  static final RegExp _b64Key = RegExp(r'^[a-zA-Z0-9_+/\\-]{22}(==)?$');

  /// Parses [input] into raw 16-byte key.
  static Uint8List toBytes(String input) {
    final value = input.trim();
    if (_hexKey.hasMatch(value)) {
      final out = Uint8List(16);
      for (var i = 0; i < 16; i++) {
        out[i] = int.parse(value.substring(i * 2, i * 2 + 2), radix: 16);
      }
      return out;
    }
    if (_b64Key.hasMatch(value)) {
      final std = value.replaceAll('-', '+').replaceAll('_', '/');
      final decoded = base64Decode(base64.normalize(std));
      if (decoded.length == 16) return Uint8List.fromList(decoded);
    }
    throw ArgumentError('CENC 密钥需要 16 字节的十六进制或 Base64 编码');
  }

  /// Returns lowercase 32-char hex string (directly accepted by FFmpeg/mpv `decryption_key`).
  static String toHex(String input) {
    final bytes = toBytes(input);
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// Returns unpadded Base64URL string (ClearKey JWK `k` format).
  static String toBase64Url(String input) {
    return base64UrlEncode(toBytes(input)).replaceAll('=', '');
  }
}
