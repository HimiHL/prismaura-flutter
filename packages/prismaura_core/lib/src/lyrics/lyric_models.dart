class LyricWord {
  const LyricWord({
    required this.startMs,
    required this.text,
    this.endMs,
  });

  final int startMs;
  final String text;
  final int? endMs;

  LyricWord copyWith({int? startMs, String? text, int? endMs}) => LyricWord(
        startMs: startMs ?? this.startMs,
        text: text ?? this.text,
        endMs: endMs ?? this.endMs,
      );
}

class LyricLine {
  const LyricLine({
    required this.timeMs,
    required this.text,
    this.translation,
    this.words,
    this.additionalLines = const [],
    this.endMs,
    this.romanization,
    this.voice,
  });

  final int timeMs;
  final String text;
  final String? translation;
  final List<LyricWord>? words;
  final List<String> additionalLines;
  final int? endMs;
  final String? romanization;
  final String? voice;

  bool get isWordTimed => words != null && words!.isNotEmpty;

  List<String> get supportingLines {
    final seen = <String>{};
    final out = <String>[];
    for (final candidate in [
      if (translation != null) translation!,
      if (romanization != null) romanization!,
      ...additionalLines,
    ]) {
      final clean = candidate.trim();
      if (clean.isNotEmpty && clean != text && seen.add(clean)) {
        out.add(clean);
      }
    }
    return out;
  }

  int? get knownEndMs {
    if (endMs != null) return endMs;
    if (words == null || words!.isEmpty) return null;
    if (words!.last.endMs == null) return null;
    var maxEnd = 0;
    for (final w in words!) {
      final v = w.endMs ?? w.startMs;
      if (v > maxEnd) maxEnd = v;
    }
    return maxEnd;
  }

  LyricLine copyWith({
    int? timeMs,
    String? text,
    String? translation,
    List<LyricWord>? words,
    List<String>? additionalLines,
    int? endMs,
    String? romanization,
    String? voice,
  }) =>
      LyricLine(
        timeMs: timeMs ?? this.timeMs,
        text: text ?? this.text,
        translation: translation ?? this.translation,
        words: words ?? this.words,
        additionalLines: additionalLines ?? this.additionalLines,
        endMs: endMs ?? this.endMs,
        romanization: romanization ?? this.romanization,
        voice: voice ?? this.voice,
      );
}

/// Binary search for the active lyric line at [ms]; returns -1 before first line.
int lyricLineIndexAt(List<LyricLine> lines, int ms) {
  if (lines.isEmpty || ms < lines.first.timeMs) return -1;
  var low = 0;
  var high = lines.length - 1;
  while (low < high) {
    final mid = (low + high + 1) >> 1;
    if (lines[mid].timeMs <= ms) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }
  return low;
}

/// Display cue keeping instrumental intervals separate from lyric lines
/// (ported from PrismAura TV `Lyrics.kt`).
sealed class LyricCue {
  const LyricCue(this.timeMs);
  final int timeMs;
}

class LyricLineCue extends LyricCue {
  const LyricLineCue(super.timeMs, this.index);
  final int index;
}

class LyricGapCue extends LyricCue {
  const LyricGapCue(super.timeMs, this.endMs);
  final int endMs;
}

/// Builds interleaved line & instrumental-gap cues (intro/interlude >= 4s,
/// or final 4s of >= 15s plain-LRC intervals).
List<LyricCue> buildLyricCues(List<LyricLine> lines) {
  final out = <LyricCue>[];
  var latestKnownEnd = 0;
  var precedingEndKnown = true;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (precedingEndKnown && line.timeMs - latestKnownEnd >= 4000) {
      out.add(LyricGapCue(latestKnownEnd, line.timeMs));
    } else if (!precedingEndKnown &&
        i > 0 &&
        line.timeMs - lines[i - 1].timeMs >= 15000 &&
        line.timeMs - latestKnownEnd >= 4000) {
      out.add(LyricGapCue(line.timeMs - 4000, line.timeMs));
    }
    out.add(LyricLineCue(line.timeMs, i));
    final end = line.knownEndMs;
    if (end != null && end > line.timeMs) {
      precedingEndKnown = true;
      if (end > latestKnownEnd) latestKnownEnd = end;
    } else {
      precedingEndKnown = false;
    }
  }
  return out;
}

/// Musical word sweep progress with up to 100ms visual lead anticipation
/// (ported from PrismAura TV `PrismPlayerUi.kt#lyricWordProgress`).
double lyricWordProgress(
  LyricWord word, {
  int? nextStartMs,
  required int positionMs,
  int? previousEndMs,
}) {
  final end = word.endMs ?? nextStartMs ?? (word.startMs + 400);
  final gap = previousEndMs == null ? null : (word.startMs - previousEndMs);
  var lead = 0;
  if (gap != null && gap >= 1 && gap <= 180) {
    final tenth = ((end - word.startMs) < 0 ? 0 : (end - word.startMs)) ~/ 10;
    lead = gap < 100 ? gap : 100;
    if (tenth < lead) lead = tenth;
  }
  final visualStart = word.startMs - lead;
  final span = (end - visualStart) < 1 ? 1 : (end - visualStart);
  return ((positionMs - visualStart) / span).clamp(0.0, 1.0);
}
