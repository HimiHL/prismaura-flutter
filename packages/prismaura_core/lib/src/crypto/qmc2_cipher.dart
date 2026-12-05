import 'dart:convert';
import 'dart:typed_data';

/// QMC2 Map/RC4 and Tencent TEA decryption, ported from PrismAura's
/// `Qmc2Cipher.java` (adapted from Jixun Wu's MIT-licensed qmc2-crypto/tc_tea).
/// Immutable key state: any byte range can be decrypted independently (supports Range seeking).
class Qmc2Cipher {
  Qmc2Cipher._(Uint8List bytes) {
    if (bytes.isEmpty || (bytes.length > 300 && bytes.length != 512)) {
      throw ArgumentError('不支持的 QMC2 密钥类型');
    }
    _key = List<int>.generate(bytes.length, (i) => bytes[i] & 0xFF);
    if (_key.length <= 300) {
      _seed = null;
      _hash = 0;
      return;
    }
    final seed = List<int>.generate(_key.length, (i) => i & 0xFF);
    var j = 0;
    for (var i = 0; i < seed.length; i++) {
      j = (j + seed[i] + _key[i]) % seed.length;
      final tmp = seed[i];
      seed[i] = seed[j];
      seed[j] = tmp;
    }
    _seed = seed;
    var value = 1;
    for (final next in _key) {
      if (next == 0) continue;
      final product = (value * next) & 0xFFFFFFFF;
      if (product == 0 || product <= value) break;
      value = product;
    }
    _hash = value;
  }

  static const int _segment = 5120;
  static const List<int> _simpleKey = [
    0x69,
    0x56,
    0x46,
    0x38,
    0x2b,
    0x20,
    0x15,
    0x0b,
  ];
  static final Uint8List _v2Prefix =
      Uint8List.fromList(ascii.encode('QQMusic EncV2,Key:'));
  static final Uint8List _v2Key1 =
      Uint8List.fromList(ascii.encode(r'386ZJY!@#*$%^&)('));
  static final Uint8List _v2Key2 =
      Uint8List.fromList(ascii.encode(r'**#!(#$%&^a1cZ,T'));
  static final RegExp _base64Chars = RegExp(r'^[A-Za-z0-9+/=\r\n]+$');

  late final List<int> _key;
  late final List<int>? _seed;
  late final int _hash;

  /// Creates a [Qmc2Cipher] directly from a derived key (useful for unit tests).
  factory Qmc2Cipher.fromDerivedKey(Uint8List derived) =>
      Qmc2Cipher._(derived);

  /// Parses a Base64-encoded QMC2 `ekey` (supporting both EncV1 and EncV2).
  factory Qmc2Cipher.fromEkey(String raw) {
    if (raw.length > 8192) throw _invalidKey();
    final encoded = raw.trim();
    try {
      return _parse(encoded);
    } on ArgumentError {
      if (encoded.length > 704) {
        try {
          return _parse(encoded.substring(encoded.length - 704));
        } on ArgumentError {
          // fall through
        }
      }
      throw _invalidKey();
    }
  }

  static Qmc2Cipher _parse(String encoded) {
    var value = _decodeBase64(encoded);
    if (_startsWith(value, _v2Prefix)) {
      final first = _teaDecrypt(
        Uint8List.sublistView(value, _v2Prefix.length),
        _v2Key1,
      );
      final second = _teaDecrypt(first, _v2Key2);
      value = _decodeBase64(ascii.decode(second));
      first.fillRange(0, first.length, 0);
      second.fillRange(0, second.length, 0);
    }
    if (value.length < 24) throw _invalidKey();
    final teaKey = Uint8List(16);
    for (var i = 0; i < 8; i++) {
      teaKey[i * 2] = _simpleKey[i];
      teaKey[i * 2 + 1] = value[i];
    }
    final body = _teaDecrypt(Uint8List.sublistView(value, 8), teaKey);
    final derived = Uint8List(8 + body.length);
    derived.setRange(0, 8, value);
    derived.setRange(8, derived.length, body);
    try {
      return Qmc2Cipher._(derived);
    } finally {
      teaKey.fillRange(0, teaKey.length, 0);
      body.fillRange(0, body.length, 0);
      value.fillRange(0, value.length, 0);
      derived.fillRange(0, derived.length, 0);
    }
  }

  static Uint8List _decodeBase64(String value) {
    final cleaned = value.replaceAll(RegExp(r'[\r\n]'), '');
    if (cleaned.isEmpty ||
        cleaned.length > 8192 ||
        !_base64Chars.hasMatch(cleaned)) {
      throw _invalidKey();
    }
    try {
      return base64Decode(base64.normalize(cleaned));
    } catch (_) {
      throw _invalidKey();
    }
  }

  /// Decrypts [buffer] in-place starting at [offset] for [length] bytes,
  /// corresponding to file byte [position].
  void decrypt(int position, Uint8List buffer, [int offset = 0, int? length]) {
    final len = length ?? (buffer.length - offset);
    if (position < 0 ||
        offset < 0 ||
        len < 0 ||
        offset + len > buffer.length) {
      throw ArgumentError('无效的音频字节范围');
    }
    final seed = _seed;
    if (seed == null) {
      for (var i = 0; i < len; i++) {
        var at = position + i;
        if (at > 0x7fff) at %= 0x7fff;
        final index = (at * at + 71214) % _key.length;
        final rotation = (index + 4) & 7;
        final mask = ((_key[index] << rotation) | (_key[index] >>> rotation)) & 0xFF;
        buffer[offset + i] ^= mask;
      }
      return;
    }

    var pos = position;
    var off = offset;
    final end = offset + len;

    while (off < end && pos < 128) {
      buffer[off++] ^= _key[_segmentKey(pos, _key[pos & 511])] & 0xFF;
      pos++;
    }

    while (off < end) {
      final id = pos ~/ _segment;
      final within = pos % _segment;
      final count = (end - off) < (_segment - within)
          ? (end - off)
          : (_segment - within);
      final discard = within + _segmentKey(id, _key[id & 511]);
      final state = List<int>.of(seed);
      var j = 0;
      var k = 0;
      for (var i = -discard; i < count; i++) {
        j = (j + 1) & 511;
        k = (k + state[j]) & 511;
        final tmp = state[j];
        state[j] = state[k];
        state[k] = tmp;
        if (i >= 0) {
          buffer[off + i] ^= state[(state[j] + state[k]) & 511] & 0xFF;
        }
      }
      off += count;
      pos += count;
    }
  }

  int _segmentKey(int id, int value) {
    if (value == 0) return 511;
    return ((_hash / ((id + 1) * value) * 100).floor()) & 511;
  }

  static Uint8List _teaDecrypt(Uint8List encrypted, Uint8List key) {
    if (key.length != 16 ||
        encrypted.length < 16 ||
        encrypted.length % 8 != 0) {
      throw _invalidKey();
    }
    final result = Uint8List.fromList(encrypted);
    final words = [
      _readU32(key, 0),
      _readU32(key, 4),
      _readU32(key, 8),
      _readU32(key, 12),
    ];

    for (var block = 0; block < result.length; block += 8) {
      if (block > 0) {
        for (var i = 0; i < 8; i++) {
          result[block + i] ^= result[block - 8 + i];
        }
      }
      var y = _readU32(result, block);
      var z = _readU32(result, block + 4);
      var sum = 0xe3779b90;
      for (var round = 0; round < 16; round++) {
        z = (z -
                ((((y << 4) & 0xFFFFFFFF) + words[2]) ^
                    ((y + sum) & 0xFFFFFFFF) ^
                    (((y >>> 5) + words[3]) & 0xFFFFFFFF))) &
            0xFFFFFFFF;
        y = (y -
                ((((z << 4) & 0xFFFFFFFF) + words[0]) ^
                    ((z + sum) & 0xFFFFFFFF) ^
                    (((z >>> 5) + words[1]) & 0xFFFFFFFF))) &
            0xFFFFFFFF;
        sum = (sum - 0x9e3779b9) & 0xFFFFFFFF;
      }
      _writeU32(result, block, y);
      _writeU32(result, block + 4, z);
    }

    for (var i = 8; i < result.length; i++) {
      result[i] ^= encrypted[i - 8];
    }
    final start = 3 + (result[0] & 7);
    final end = result.length - 7;
    if (start > end) throw _invalidKey();
    for (var i = end; i < result.length; i++) {
      if (result[i] != 0) throw _invalidKey();
    }
    final plain = Uint8List.fromList(result.sublist(start, end));
    result.fillRange(0, result.length, 0);
    return plain;
  }

  static int _readU32(Uint8List bytes, int at) =>
      ((bytes[at] & 0xFF) << 24) |
      ((bytes[at + 1] & 0xFF) << 16) |
      ((bytes[at + 2] & 0xFF) << 8) |
      (bytes[at + 3] & 0xFF);

  static void _writeU32(Uint8List bytes, int at, int value) {
    bytes[at] = (value >>> 24) & 0xFF;
    bytes[at + 1] = (value >>> 16) & 0xFF;
    bytes[at + 2] = (value >>> 8) & 0xFF;
    bytes[at + 3] = value & 0xFF;
  }

  static bool _startsWith(Uint8List bytes, Uint8List prefix) {
    if (bytes.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return true;
  }

  static ArgumentError _invalidKey() =>
      ArgumentError('加密音频密钥无效或当前版本不支持此密钥');
}
