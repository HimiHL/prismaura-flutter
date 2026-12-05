import 'package:xml/xml.dart';

import 'lyric_models.dart';

/// Multi-format lyric parser supporting:
/// - Plain LRC
/// - Enhanced LRC (`<mm:ss.xx>` word tags)
/// - YRC (`[start,dur](start,dur,0)word`)
/// - QRC plaintext (`[start,dur]word(start,dur)`)
/// - TTML (W3C TTML1 / Apple Music / AMLL, with `x-translation`, `x-roman`, `x-bg`, Ruby)
/// - Structured `RawLyricLine[]` draft payload
/// Plus 150ms bilingual overlay alignment & credit line filtering.
class LyricParser {
  static final RegExp _stamp =
      RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
  static final RegExp _offset =
      RegExp(r'\[offset:([+-]?\d+)\]', caseSensitive: false);
  static final RegExp _wordTag =
      RegExp(r'<(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?>');
  static final RegExp _msHeader = RegExp(r'^\[(\d+),(\d+)\]');
  static final RegExp _yrcWord = RegExp(r'\((\d+),(\d+),\d+\)');
  static final RegExp _qrcWord = RegExp(r'\((\d+),(\d+)\)');

  static const List<String> _creditRoles = [
    '作词',
    '作曲',
    '编曲',
    '制作人',
    '配唱制作人',
    '配唱',
    '人声',
    '监唱',
    '录音师',
    '混音师',
    '母带师',
    '词',
    '曲',
    '原唱',
    '演唱',
    '混音',
    '母带',
    '监制',
    '出品',
    '录音',
    '和声',
    '吉他',
    '贝斯',
    '鼓',
    '键盘',
    '弦乐',
    '发行',
    '统筹',
    '策划',
    '宣传',
    '推广',
    '设计',
  ];

  static bool _isCredit(String text) {
    final colon = text.indexOf(RegExp(r'[:：]'));
    if (colon <= 0 || colon > 20) return false;
    final parts = text.substring(0, colon).split(RegExp(r'[/／、]'));
    return parts.every((part) {
      final role = part.trim();
      return _creditRoles.any((r) => role.endsWith(r));
    });
  }

  static List<LyricLine> parse(
    String raw, {
    String translation = '',
    String romanization = '',
  }) {
    final original = _groupLines(_parseLines(raw));
    return _alignLrcOverlay(
      original,
      translationLrc: translation,
      romanizationLrc: romanization,
      applyTranslation: true,
      applyRomanization: true,
    );
  }

  static List<LyricLine> parsePayload(Map<String, dynamic> payload) {
    final trans = payload['translation']?.toString() ?? '';
    final roma = payload['romanization']?.toString() ?? '';
    if (payload['lines'] is List) {
      final structured = parseStructured(
        payload['lines'] as List,
        translation: trans,
        romanization: roma,
      );
      if (structured.isNotEmpty) return structured;
    }
    final raw = payload['rawLrc']?.toString() ?? payload['lrc']?.toString() ?? '';
    if (raw.trim().isEmpty) return const [];
    return parse(raw, translation: trans, romanization: roma);
  }

  static List<LyricLine> parseStructured(
    List<dynamic> lines, {
    String translation = '',
    String romanization = '',
  }) {
    if (lines.isEmpty) return const [];
    final parsed = <LyricLine>[];
    for (final rawItem in lines.take(5000)) {
      if (rawItem is! Map) continue;
      final startMs = _finiteMs(rawItem['start']);
      if (startMs == null) continue;
      final clampedStart = startMs < 0 ? 0 : startMs;
      final rawEnd = _finiteMs(rawItem['end']);
      final endMs =
          (rawEnd != null && rawEnd >= clampedStart) ? rawEnd : null;

      final rawOriginal = rawItem['original'];
      String text;
      List<LyricWord>? words;
      if (rawOriginal is String) {
        if (rawOriginal.trim().isEmpty) continue;
        text = rawOriginal;
      } else if (rawOriginal is List) {
        final sb = StringBuffer();
        final segWords = <LyricWord>[];
        var allTimed = true;
        for (final seg in rawOriginal.take(500)) {
          if (seg is! Map || seg['text'] is! String) {
            allTimed = false;
            continue;
          }
          final segText = seg['text'] as String;
          sb.write(segText);
          if (segText.isEmpty) continue;
          final sStart = _finiteMs(seg['start']);
          if (sStart == null) {
            allTimed = false;
          } else if (allTimed) {
            final sClamped = sStart < 0 ? 0 : sStart;
            final sEnd = _finiteMs(seg['end']);
            segWords.add(LyricWord(
              startMs: sClamped,
              text: segText,
              endMs: (sEnd != null && sEnd >= sClamped) ? sEnd : null,
            ));
          }
        }
        text = sb.toString();
        if (text.trim().isEmpty) continue;
        words = (allTimed && segWords.isNotEmpty) ? segWords : null;
      } else {
        continue;
      }

      parsed.add(LyricLine(
        timeMs: clampedStart,
        text: text,
        translation: _structuredAux(rawItem['translation']),
        romanization: _structuredAux(rawItem['romanization']),
        words: words,
        endMs: endMs,
        voice: rawItem['voice']?.toString().trim(),
      ));
    }
    if (parsed.isEmpty) return const [];
    parsed.sort((a, b) => a.timeMs.compareTo(b.timeMs));
    return _alignLrcOverlay(
      parsed,
      translationLrc: translation,
      romanizationLrc: romanization,
      applyTranslation: parsed.every((l) => (l.translation ?? '').trim().isEmpty),
      applyRomanization:
          parsed.every((l) => (l.romanization ?? '').trim().isEmpty),
    );
  }

  static int? _finiteMs(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num && raw.isFinite) return raw.round();
    return null;
  }

  static String? _structuredAux(dynamic raw) {
    if (raw is String) return raw.trim().isEmpty ? null : raw;
    if (raw is List) {
      final sb = StringBuffer();
      for (final seg in raw.take(500)) {
        if (seg is Map && seg['text'] is String) sb.write(seg['text']);
      }
      final out = sb.toString();
      return out.trim().isEmpty ? null : out;
    }
    return null;
  }

  static List<LyricLine> _alignLrcOverlay(
    List<LyricLine> lines, {
    required String translationLrc,
    required String romanizationLrc,
    required bool applyTranslation,
    required bool applyRomanization,
  }) {
    final translated = (applyTranslation && translationLrc.trim().isNotEmpty)
        ? _groupLines(_parseLines(translationLrc))
        : const <LyricLine>[];
    final romanized = (applyRomanization && romanizationLrc.trim().isNotEmpty)
        ? _groupLines(_parseLines(romanizationLrc))
        : const <LyricLine>[];
    if (translated.isEmpty && romanized.isEmpty) return lines;

    LyricLine? nearest(List<LyricLine> pool, int targetMs) {
      LyricLine? best;
      var bestDiff = 151;
      for (final item in pool) {
        final diff = (item.timeMs - targetMs).abs();
        if (diff < bestDiff) {
          bestDiff = diff;
          best = item;
        }
      }
      return best;
    }

    return lines.map((line) {
      final tMatch = translated.isNotEmpty ? nearest(translated, line.timeMs) : null;
      final rMatch = romanized.isNotEmpty ? nearest(romanized, line.timeMs) : null;
      final nextTrans = tMatch?.text ?? line.translation;
      final nextRoma = rMatch?.text ?? line.romanization;
      final extra = <String>[];
      final seen = <String>{
        line.text,
        if (nextTrans != null) nextTrans,
        if (nextRoma != null) nextRoma,
      };
      for (final s in [
        ...line.supportingLines,
        ...?tMatch?.supportingLines,
        ...?rMatch?.supportingLines,
      ]) {
        if (s.trim().isNotEmpty && seen.add(s)) extra.add(s);
      }
      return line.copyWith(
        translation: nextTrans,
        romanization: nextRoma,
        additionalLines: extra,
      );
    }).toList();
  }

  static List<LyricLine> _groupLines(List<LyricLine> lines) {
    final filtered = lines
        .where((l) => l.text.trim().isNotEmpty && !_isCredit(l.text))
        .toList()
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));

    final byTime = <int, List<LyricLine>>{};
    for (final line in filtered) {
      byTime.putIfAbsent(line.timeMs, () => []).add(line);
    }

    final result = <LyricLine>[];
    for (final group in byTime.values) {
      final main = group.firstWhere(
        (l) => l.isWordTimed,
        orElse: () => group.first,
      );
      int? maxEnd;
      for (final l in group) {
        final e = l.knownEndMs;
        if (e != null && (maxEnd == null || e > maxEnd)) maxEnd = e;
      }
      final extra = <String>[];
      final seen = <String>{
        main.text,
        if (main.translation != null) main.translation!,
        if (main.romanization != null) main.romanization!,
      };
      for (final l in group) {
        for (final s in [l.text, ...l.supportingLines]) {
          if (s.trim().isNotEmpty && seen.add(s)) extra.add(s);
        }
      }
      result.add(main.copyWith(endMs: maxEnd, additionalLines: extra));
    }
    return result;
  }

  static List<LyricLine> _parseLines(String raw) {
    final trimmed = raw.replaceFirst(RegExp(r'^[\uFEFF\s]+'), '');
    if (trimmed.startsWith('<')) return _TtmlParser.parse(trimmed);

    final offsetMatch = _offset.firstMatch(raw);
    final adjustment =
        offsetMatch == null ? 0 : (int.tryParse(offsetMatch.group(1)!) ?? 0);

    final lines = <LyricLine>[];
    for (final line in raw.split(RegExp(r'\r?\n')).take(5000)) {
      lines.addAll(_parseLine(line, adjustment));
    }

    // Bare LRC stamps close the preceding vocal group.
    final byTime = <int, List<LyricLine>>{};
    for (final l in lines) {
      byTime.putIfAbsent(l.timeMs, () => []).add(l);
    }
    final sortedTimes = byTime.keys.toList()..sort((a, b) => b.compareTo(a));
    int? nextBlank;
    final closed = <List<LyricLine>>[];
    for (final t in sortedTimes) {
      final group = byTime[t]!;
      final vocals = group.where((l) => l.text.trim().isNotEmpty).toList();
      final end = nextBlank;
      nextBlank = vocals.isEmpty ? t : null;
      closed.add(vocals
          .map((l) =>
              (end != null && l.knownEndMs == null) ? l.copyWith(endMs: end) : l)
          .toList());
    }
    return closed.reversed.expand((e) => e).toList();
  }

  static List<LyricLine> _parseLine(String line, int adjustment) {
    final content = line.replaceAll('\uFEFF', '').trimLeft();
    if (content.isEmpty || content.startsWith('{')) return const [];
    if (_wordTag.hasMatch(content)) return _parseEnhanced(content, adjustment);
    if (_msHeader.hasMatch(content)) return _parseMsLine(content, adjustment);
    return _parsePlain(content, adjustment);
  }

  static int _stampMs(RegExpMatch match) {
    final minutes = int.tryParse(match.group(1) ?? '');
    final seconds = int.tryParse(match.group(2) ?? '');
    if (minutes == null || seconds == null || seconds >= 60) return -1;
    final fracStr = (match.group(3) ?? '').padRight(3, '0').substring(0, 3);
    final frac = int.tryParse(fracStr) ?? 0;
    return minutes * 60000 + seconds * 1000 + frac;
  }

  static List<LyricLine> _parsePlain(String line, int adjustment) {
    final matches = _stamp.allMatches(line).toList();
    if (matches.isEmpty) return const [];
    final text = line.replaceAll(_stamp, '').trim();
    final out = <LyricLine>[];
    for (final m in matches) {
      final t = _stampMs(m);
      if (t < 0) continue;
      final adj = t + adjustment;
      out.add(LyricLine(timeMs: adj < 0 ? 0 : adj, text: text));
    }
    return out;
  }

  static List<LyricLine> _parseEnhanced(String line, int adjustment) {
    final stamps = _stamp.allMatches(line).toList();
    if (stamps.isEmpty) return const [];
    final firstTime = _stampMs(stamps.first);
    if (firstTime < 0) return const [];
    final tags = _wordTag.allMatches(line).toList();
    final parts = line.split(_wordTag);
    if (parts.length != tags.length + 1) return const [];
    final times = tags.map(_stampMs).toList();
    if (times.any((t) => t < 0)) return const [];

    final segments = <LyricWord>[
      LyricWord(
        startMs: firstTime,
        text: parts[0].replaceAll(_stamp, ''),
        endMs: times.first,
      ),
    ];
    for (var i = 0; i < tags.length; i++) {
      segments.add(LyricWord(
        startMs: times[i],
        text: parts[i + 1],
        endMs: i + 1 < times.length ? times[i + 1] : null,
      ));
    }
    final trimmed = trimWords(segments);
    if (trimmed.isEmpty) return const [];
    final text = trimmed.map((w) => w.text).join();

    final out = <LyricLine>[];
    for (final m in stamps) {
      final t = _stampMs(m);
      if (t < 0) continue;
      final shift = t - firstTime + adjustment;
      final words = trimmed.map((w) {
        final s = w.startMs + shift;
        final e = w.endMs == null ? null : (w.endMs! + shift);
        return LyricWord(
          startMs: s < 0 ? 0 : s,
          text: w.text,
          endMs: e == null ? null : (e < 0 ? 0 : e),
        );
      }).toList();
      final lineTime = t + adjustment;
      out.add(LyricLine(
        timeMs: lineTime < 0 ? 0 : lineTime,
        text: text,
        words: words,
      ));
    }
    return out;
  }

  static List<LyricLine> _parseMsLine(String line, int adjustment) {
    final header = _msHeader.firstMatch(line);
    if (header == null) return const [];
    final lineStart = int.tryParse(header.group(1)!) ?? -1;
    if (lineStart < 0) return const [];
    final rest = line.substring(header.end);
    final yrc = _yrcWord.allMatches(rest).toList();
    final qrc = _qrcWord.allMatches(rest).toList();

    final rawWords = yrc.isNotEmpty
        ? _parseYrcWords(rest, yrc)
        : (qrc.isNotEmpty ? _parseQrcWords(rest, qrc) : const <LyricWord>[]);
    final words = trimWords(rawWords);
    final text = (yrc.isEmpty && qrc.isEmpty)
        ? rest.trim()
        : words.map((w) => w.text).join();
    if (text.isEmpty) return const [];

    final adjustedWords = words.isEmpty
        ? null
        : words.map((w) {
            final s = w.startMs + adjustment;
            final e = w.endMs == null ? null : (w.endMs! + adjustment);
            return LyricWord(
              startMs: s < 0 ? 0 : s,
              text: w.text,
              endMs: e == null ? null : (e < 0 ? 0 : e),
            );
          }).toList();

    final dur = int.tryParse(header.group(2)!);
    final lineEnd = (dur != null && dur > 0)
        ? ((lineStart + dur + adjustment) < 0 ? 0 : lineStart + dur + adjustment)
        : null;
    final adjStart = lineStart + adjustment;
    return [
      LyricLine(
        timeMs: adjStart < 0 ? 0 : adjStart,
        text: text,
        words: adjustedWords,
        endMs: adjustedWords == null ? lineEnd : null,
      ),
    ];
  }

  static List<LyricWord> _parseYrcWords(String rest, List<RegExpMatch> tags) {
    final words = <LyricWord>[];
    for (var i = 0; i < tags.length; i++) {
      final tag = tags[i];
      final start = int.tryParse(tag.group(1)!);
      final dur = int.tryParse(tag.group(2)!);
      if (start == null || dur == null) continue;
      final after = tag.end;
      final until = i + 1 < tags.length ? tags[i + 1].start : rest.length;
      final leading = i == 0 ? rest.substring(0, tag.start) : '';
      final segment = leading + rest.substring(after, until);
      if (segment.isEmpty) continue;
      words.add(LyricWord(startMs: start, text: segment, endMs: start + dur));
    }
    return words;
  }

  static List<LyricWord> _parseQrcWords(String rest, List<RegExpMatch> tags) {
    final words = <LyricWord>[];
    for (var i = 0; i < tags.length; i++) {
      final tag = tags[i];
      final start = int.tryParse(tag.group(1)!);
      final dur = int.tryParse(tag.group(2)!);
      if (start == null || dur == null) continue;
      final from = i == 0 ? 0 : tags[i - 1].end;
      final segment = rest.substring(from, tag.start);
      if (segment.isEmpty) continue;
      words.add(LyricWord(startMs: start, text: segment, endMs: start + dur));
    }
    final trailing = rest.substring(tags.last.end);
    if (trailing.isNotEmpty && words.isNotEmpty) {
      final last = words.last;
      words[words.length - 1] = last.copyWith(text: last.text + trailing);
    }
    return words;
  }

  static List<LyricWord> trimWords(List<LyricWord> words) {
    var start = 0;
    while (start < words.length && words[start].text.trim().isEmpty) {
      start++;
    }
    var end = words.length;
    while (end > start && words[end - 1].text.trim().isEmpty) {
      end--;
    }
    if (start >= end) return const [];
    final slice = words.sublist(start, end);
    slice[0] = slice.first.copyWith(text: slice.first.text.trimLeft());
    slice[slice.length - 1] =
        slice.last.copyWith(text: slice.last.text.trimRight());
    return slice.where((w) => w.text.isNotEmpty).toList();
  }
}

/// W3C TTML1 / Apple Music / AMLL parser (no DTD / external entities).
class _TtmlParser {
  static final RegExp _numPattern = RegExp(r'^\d+(?:\.\d+)?$');

  static List<LyricLine> parse(String raw) {
    if (raw.length > 1000000 || raw.contains('<!DOCTYPE') || raw.contains('<!ENTITY')) {
      return const [];
    }
    try {
      final doc = XmlDocument.parse(raw);
      final root = doc.rootElement;
      if (root.name.local != 'tt') return const [];

      final absolute = root.attributes.any((a) {
        final v = a.value;
        return v.contains('apple.com/') ||
            v == 'http://www.example.com/ns/amll' ||
            v == 'http://lrc.red/lyric-ttml-internal';
      });

      // Collect sidecar translations & transliterations in <head>
      final sidecar = <String, List<({String role, String text})>>{};
      for (final head in root.findElements('head')) {
        for (final el in head.descendants.whereType<XmlElement>()) {
          if (el.name.local != 'text') continue;
          final ref = el.getAttribute('for');
          if (ref == null || ref.isEmpty) continue;
          final ancestorNames =
              el.ancestors.whereType<XmlElement>().map((e) => e.name.local);
          String? role;
          if (ancestorNames.contains('translation')) {
            role = 'x-translation';
          } else if (ancestorNames.contains('transliteration')) {
            role = 'x-roman';
          }
          final text = el.innerText.trim();
          if (role != null && text.isNotEmpty) {
            sidecar.putIfAbsent(ref, () => []).add((role: role, text: text));
          }
        }
      }

      final body = root.findElements('body').firstOrNull;
      if (body == null) return const [];

      final out = <LyricLine>[];
      for (final p in body.descendants.whereType<XmlElement>()) {
        if (p.name.local != 'p') continue;
        if (out.length >= 5000) break;

        final lineStart = _parseTime(p.getAttribute('begin')) ?? 0;
        final lineEnd = _parseTime(p.getAttribute('end')) ??
            (_parseTime(p.getAttribute('dur')) != null
                ? lineStart + _parseTime(p.getAttribute('dur'))!
                : null);

        String? key;
        for (final a in p.attributes) {
          if (a.name.local == 'key' || a.name.qualified == 'xml:id') {
            key = a.value;
            break;
          }
        }

        final words = <LyricWord>[];
        final translations = <String>[];
        final romans = <String>[];
        final rubies = <String>[];
        final bgs = <String>[];
        var timed = false;

        void walk(XmlNode node, int? activeWordStart, int? activeWordEnd) {
          if (node is XmlText || node is XmlCDATA) {
            final v = node.value ?? '';
            if (v.trim().isEmpty && (v.contains('\n') || v.contains('\r'))) {
              return;
            }
            final wStart = activeWordStart ?? lineStart;
            if (words.isNotEmpty &&
                ((activeWordStart == null && v.trim().isEmpty) ||
                    (words.last.startMs == wStart &&
                        words.last.endMs == activeWordEnd))) {
              words[words.length - 1] =
                  words.last.copyWith(text: words.last.text + v);
            } else {
              words.add(LyricWord(
                startMs: wStart,
                text: v,
                endMs: activeWordEnd,
              ));
            }
            return;
          }
          if (node is! XmlElement) return;

          final role = _attrLocal(node, 'role');
          final ruby = _attrLocal(node, 'ruby');
          if (role == 'x-translation') {
            final t = node.innerText.trim();
            if (t.isNotEmpty) translations.add(t);
            return;
          }
          if (role == 'x-roman') {
            final t = node.innerText.trim();
            if (t.isNotEmpty) romans.add(t);
            return;
          }
          if (role == 'x-bg') {
            final t = node.innerText.trim();
            if (t.isNotEmpty) bgs.add(t);
            return;
          }
          if (ruby == 'text' || ruby == 'textContainer') {
            final t = node.innerText.trim();
            if (t.isNotEmpty) rubies.add(t);
            return;
          }

          int? nextStart = activeWordStart;
          int? nextEnd = activeWordEnd;
          if (node.name.local == 'span' && node.getAttribute('begin') != null) {
            final origin = absolute ? 0 : lineStart;
            final b = _parseTime(node.getAttribute('begin'));
            if (b != null) {
              timed = true;
              nextStart = origin + b;
              final e = _parseTime(node.getAttribute('end'));
              final d = _parseTime(node.getAttribute('dur'));
              nextEnd = e != null
                  ? origin + e
                  : (d != null ? nextStart + d : null);
            }
          }
          for (final child in node.children) {
            walk(child, nextStart, nextEnd);
          }
        }

        for (final child in p.children) {
          walk(child, null, null);
        }

        final trimmed = LyricParser.trimWords(words);
        if (trimmed.isEmpty) continue;

        if (key != null && sidecar.containsKey(key)) {
          for (final note in sidecar[key]!) {
            if (note.role == 'x-translation') translations.add(note.text);
            if (note.role == 'x-roman') romans.add(note.text);
          }
        }

        final filledWords = timed
            ? List<LyricWord>.generate(trimmed.length, (i) {
                final w = trimmed[i];
                final inferredEnd = w.endMs ??
                    (i + 1 < trimmed.length
                        ? trimmed[i + 1].startMs
                        : lineEnd);
                return w.copyWith(endMs: inferredEnd);
              })
            : null;

        final additional = <String>[
          ...translations.skip(1),
          ...romans.skip(1),
          if (rubies.isNotEmpty) rubies.join(),
          ...bgs,
        ].where((s) => s.trim().isNotEmpty).toSet().toList();

        out.add(LyricLine(
          timeMs: lineStart,
          text: trimmed.map((w) => w.text).join(),
          translation: translations.firstOrNull,
          romanization: romans.firstOrNull,
          words: filledWords,
          additionalLines: additional,
          endMs: timed ? null : lineEnd,
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  static String? _attrLocal(XmlElement el, String localName) {
    for (final a in el.attributes) {
      if (a.name.local == localName) return a.value;
    }
    return null;
  }

  static int? _parseTime(String? raw) {
    if (raw == null) return null;
    final value = raw.trim();
    if (value.isEmpty || value.length > 32) return null;
    if (value.contains(':')) {
      final parts = value.split(':');
      if (parts.length < 2 || parts.length > 3) return null;
      double totalSec = 0;
      for (var i = 0; i < parts.length; i++) {
        if (!_numPattern.hasMatch(parts[i])) return null;
        final n = double.tryParse(parts[i]);
        if (n == null || !n.isFinite) return null;
        totalSec = totalSec * 60 + n;
      }
      return (totalSec * 1000).floor();
    }
    var mult = 1000.0;
    var numStr = value;
    if (value.endsWith('ms')) {
      mult = 1.0;
      numStr = value.substring(0, value.length - 2);
    } else if (value.endsWith('h')) {
      mult = 3600000.0;
      numStr = value.substring(0, value.length - 1);
    } else if (value.endsWith('m')) {
      mult = 60000.0;
      numStr = value.substring(0, value.length - 1);
    } else if (value.endsWith('s')) {
      mult = 1000.0;
      numStr = value.substring(0, value.length - 1);
    }
    if (!_numPattern.hasMatch(numStr)) return null;
    final v = double.tryParse(numStr);
    if (v == null || !v.isFinite) return null;
    return (v * mult).floor();
  }
}
