import '../models/player_models.dart';

class LrcParser {
  static final RegExp _timestampRegex =
      RegExp(r'\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]');
  static final RegExp _offsetRegex =
      RegExp(r'^\[offset:([+-]?\d+)\]$', caseSensitive: false);
  static final RegExp _metadataTagRegex = RegExp(r'^\[[a-zA-Z]+:.*\]$');

  /// Parses standard LRC text into sorted [LyricLine] entries.
  /// Handles multiple timestamps per line, optional fractional seconds,
  /// and `[offset:ms]` metadata tags.
  static List<LyricLine> parseSynced(String rawLrc) {
    final lines = <LyricLine>[];
    int offsetMs = 0;

    for (final rawLine in rawLrc.split(RegExp(r'\r?\n'))) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      final offsetMatch = _offsetRegex.firstMatch(trimmed);
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1)!) ?? 0;
        continue;
      }

      final matches = _timestampRegex.allMatches(trimmed).toList();
      if (matches.isEmpty) {
        // Skip metadata tags like [ar:Artist] or [ti:Title]
        if (_metadataTagRegex.hasMatch(trimmed)) continue;
        continue;
      }

      final lyricText = trimmed.replaceAll(_timestampRegex, '').trim();
      if (lyricText.isEmpty) continue;

      for (final match in matches) {
        final min = int.parse(match.group(1)!);
        final sec = int.parse(match.group(2)!);
        final fracRaw = match.group(3) ?? '0';
        final ms = int.parse(fracRaw.padRight(3, '0').substring(0, 3));

        final totalMs = (min * 60 + sec) * 1000 + ms + offsetMs;
        lines.add(
          LyricLine(
            Duration(milliseconds: totalMs < 0 ? 0 : totalMs),
            lyricText,
          ),
        );
      }
    }

    lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return lines;
  }

  /// Parses plain (non-timestamped) lyrics into lines with zero timestamps.
  static List<LyricLine> parsePlain(String rawText) {
    return rawText
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .map((line) => LyricLine(Duration.zero, line))
        .toList();
  }

  /// Parses raw text as synced LRC if timestamps exist, otherwise plain lyrics.
  static LyricsData parseAuto(String rawText, {required String sourceLabel}) {
    final synced = parseSynced(rawText);
    if (synced.isNotEmpty) {
      return LyricsData(
        lines: synced,
        isSynced: true,
        sourceLabel: sourceLabel,
      );
    }

    final plain = parsePlain(rawText);
    return LyricsData(
      lines: plain,
      isSynced: false,
      sourceLabel: sourceLabel,
    );
  }
}
