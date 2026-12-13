import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/player_models.dart';
import 'library_storage.dart';
import 'lrc_parser.dart';

class LyricsService {
  final LibraryStorage storage;
  final http.Client _httpClient;

  LyricsService({
    required this.storage,
    http.Client? httpClient,
  }) : _httpClient = httpClient ?? http.Client();

  /// Loads lyrics offline-first:
  /// 1. Local app cache (user-edited, imported, or previously fetched lyrics)
  /// 2. Sidecar `.lrc` or `.txt` file beside the audio file
  /// 3. Optional LRCLIB lookup if [allowOnlineFallback] is true
  Future<LyricsData?> loadLyrics(
    TrackItem track, {
    bool allowOnlineFallback = true,
  }) async {
    // 1. Check local cache first (allows user overrides and offline replay)
    final cached = await storage.readCachedLyrics(track.path);
    if (cached != null) {
      final rawText = cached['rawText'] as String? ?? '';
      final source = cached['sourceLabel'] as String? ?? 'Offline Cache';
      final parsed = LrcParser.parseAuto(rawText, sourceLabel: source);
      if (parsed.isNotEmpty) return parsed;
    }

    // 2. Check sidecar .lrc or .txt file next to the audio file
    final sidecar = await _readSidecarLyrics(track.path);
    if (sidecar != null && sidecar.isNotEmpty) {
      return sidecar;
    }

    // 3. Optional online lookup via LRCLIB (automatically cached for offline use)
    if (!allowOnlineFallback) return null;
    return _fetchFromLrclib(track);
  }

  Future<LyricsData?> _readSidecarLyrics(String audioPath) async {
    final dir = p.dirname(audioPath);
    final baseName = p.basenameWithoutExtension(audioPath);

    for (final ext in const ['.lrc', '.LRC', '.txt']) {
      final candidate = File(p.join(dir, '$baseName$ext'));
      if (await candidate.exists()) {
        try {
          final content = await candidate.readAsString();
          final parsed = LrcParser.parseAuto(
            content,
            sourceLabel: 'Local ${p.basename(candidate.path)}',
          );
          if (parsed.isNotEmpty) return parsed;
        } catch (_) {
          // Ignore unreadable sidecar files and continue searching
        }
      }
    }
    return null;
  }

  Future<LyricsData?> _fetchFromLrclib(TrackItem track) async {
    try {
      final cleanArtist =
          track.artist == 'Unknown Artist' ? '' : track.artist.trim();
      final queryText = '$cleanArtist ${track.title}'.trim();
      if (queryText.isEmpty) return null;

      final uri = Uri.parse(
        'https://lrclib.net/api/search?q=${Uri.encodeComponent(queryText)}',
      );
      final response = await _httpClient.get(
        uri,
        headers: const {'User-Agent': 'NozomiWindowsPlayer/1.0.0'},
      ).timeout(const Duration(seconds: 6));

      if (response.statusCode != 200) return null;

      final decoded = jsonDecode(response.body);
      if (decoded is! List) return null;

      Map<String, dynamic>? syncedMatch;
      Map<String, dynamic>? plainMatch;

      for (final item in decoded) {
        if (item is! Map<String, dynamic>) continue;
        final synced = item['syncedLyrics'] as String?;
        if (synced != null && synced.trim().isNotEmpty) {
          syncedMatch = item;
          break;
        }
        final plain = item['plainLyrics'] as String?;
        if (plainMatch == null && plain != null && plain.trim().isNotEmpty) {
          plainMatch = item;
        }
      }

      if (syncedMatch != null) {
        final raw = syncedMatch['syncedLyrics'] as String;
        final parsed = LrcParser.parseSynced(raw);
        if (parsed.isNotEmpty) {
          await storage.writeCachedLyrics(
            trackPath: track.path,
            rawText: raw,
            isSynced: true,
            sourceLabel: 'Cached (LRCLIB)',
          );
          return LyricsData(
            lines: parsed,
            isSynced: true,
            sourceLabel: 'Synced (Cached Offline)',
          );
        }
      }

      if (plainMatch != null) {
        final raw = plainMatch['plainLyrics'] as String;
        final parsed = LrcParser.parsePlain(raw);
        if (parsed.isNotEmpty) {
          await storage.writeCachedLyrics(
            trackPath: track.path,
            rawText: raw,
            isSynced: false,
            sourceLabel: 'Cached Plain Lyrics',
          );
          return LyricsData(
            lines: parsed,
            isSynced: false,
            sourceLabel: 'Plain Lyrics (Cached)',
          );
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Saves user-imported or manually pasted lyrics for offline playback.
  Future<LyricsData> saveCustomLyrics(
    TrackItem track,
    String rawText, {
    String sourceLabel = 'Saved Offline',
  }) async {
    final parsed = LrcParser.parseAuto(rawText, sourceLabel: sourceLabel);
    await storage.writeCachedLyrics(
      trackPath: track.path,
      rawText: rawText,
      isSynced: parsed.isSynced,
      sourceLabel: sourceLabel,
    );
    return parsed;
  }

  /// Helper to format a [TrackItem] from a filename ("Artist - Title.mp3").
  static TrackItem trackFromFilePath(String filePath) {
    final baseName = p.basenameWithoutExtension(filePath);
    final parts = baseName.split(' - ');
    final artist = parts.length > 1 ? parts.first.trim() : 'Unknown Artist';
    final title =
        parts.length > 1 ? parts.sublist(1).join(' - ').trim() : baseName;
    return TrackItem(
      path: filePath,
      title: title.isEmpty ? baseName : title,
      artist: artist.isEmpty ? 'Unknown Artist' : artist,
    );
  }
}
