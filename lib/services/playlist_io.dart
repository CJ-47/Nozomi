import 'dart:convert';
import 'package:path/path.dart' as p;

import '../models/player_models.dart';
import 'lyrics_service.dart';

class ParsedPlaylist {
  final String name;
  final List<TrackItem> tracks;

  const ParsedPlaylist({
    required this.name,
    required this.tracks,
  });
}

class PlaylistIO {
  static String serializeM3u(
    UserPlaylist playlist,
    Map<String, TrackItem> tracksByPath,
  ) {
    final buf = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#PLAYLIST:${playlist.name}');

    for (final path in playlist.trackPaths) {
      final track = tracksByPath[path] ?? LyricsService.trackFromFilePath(path);
      buf.writeln('#EXTINF:-1,${track.artist} - ${track.title}');
      buf.writeln(path);
    }
    return buf.toString();
  }

  static String serializeJson(
    UserPlaylist playlist,
    Map<String, TrackItem> tracksByPath,
  ) {
    final tracks = playlist.trackPaths
        .map((path) => tracksByPath[path] ?? LyricsService.trackFromFilePath(path))
        .map((t) => t.toJson())
        .toList();

    return const JsonEncoder.withIndent('  ').convert({
      'name': playlist.name,
      'tracks': tracks,
    });
  }

  static ParsedPlaylist parsePlaylistContent(
    String content, {
    required String filePath,
  }) {
    final fallbackName = p.basenameWithoutExtension(filePath).trim();
    final defaultName = fallbackName.isEmpty ? 'Imported Playlist' : fallbackName;
    final ext = p.extension(filePath).toLowerCase();

    if (ext == '.json') {
      return _parseJson(content, defaultName);
    }
    return _parseM3u(content, filePath: filePath, defaultName: defaultName);
  }

  static ParsedPlaylist _parseJson(String content, String defaultName) {
    final decoded = jsonDecode(content);
    if (decoded is! Map<String, dynamic>) {
      return ParsedPlaylist(name: defaultName, tracks: const []);
    }

    final rawName = (decoded['name'] as String?)?.trim();
    final name =
        (rawName != null && rawName.isNotEmpty) ? rawName : defaultName;

    final seen = <String>{};
    final tracks = <TrackItem>[];

    final rawTracks = decoded['tracks'];
    if (rawTracks is List) {
      for (final item in rawTracks) {
        if (item is Map<String, dynamic>) {
          final track = TrackItem.fromJson(item);
          if (track.path.isNotEmpty && seen.add(track.path)) {
            tracks.add(track);
          }
        }
      }
    }

    final rawPaths = decoded['trackPaths'];
    if (rawPaths is List) {
      for (final item in rawPaths) {
        if (item is String && item.trim().isNotEmpty && seen.add(item)) {
          tracks.add(LyricsService.trackFromFilePath(item));
        }
      }
    }

    return ParsedPlaylist(name: name, tracks: tracks);
  }

  static ParsedPlaylist _parseM3u(
    String content, {
    required String filePath,
    required String defaultName,
  }) {
    final baseDir = p.dirname(filePath);
    String name = defaultName;
    String? pendingTitle;
    final seen = <String>{};
    final tracks = <TrackItem>[];

    for (final rawLine in const LineSplitter().convert(content)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      if (line.startsWith('#PLAYLIST:')) {
        final parsedName = line.substring('#PLAYLIST:'.length).trim();
        if (parsedName.isNotEmpty) {
          name = parsedName;
        }
        continue;
      }

      if (line.startsWith('#EXTINF:')) {
        final commaIdx = line.indexOf(',');
        if (commaIdx != -1 && commaIdx + 1 < line.length) {
          pendingTitle = line.substring(commaIdx + 1).trim();
        }
        continue;
      }

      if (line.startsWith('#')) {
        continue;
      }

      final resolvedPath = p.isAbsolute(line)
          ? p.normalize(line)
          : p.normalize(p.join(baseDir, line));

      if (!seen.add(resolvedPath)) {
        pendingTitle = null;
        continue;
      }

      TrackItem track = LyricsService.trackFromFilePath(resolvedPath);
      if (pendingTitle != null && pendingTitle.isNotEmpty) {
        final dashIdx = pendingTitle.indexOf(' - ');
        if (dashIdx > 0) {
          track = TrackItem(
            path: resolvedPath,
            artist: pendingTitle.substring(0, dashIdx).trim(),
            title: pendingTitle.substring(dashIdx + 3).trim(),
          );
        } else {
          track = TrackItem(
            path: resolvedPath,
            title: pendingTitle,
            artist: track.artist,
          );
        }
      }
      pendingTitle = null;
      tracks.add(track);
    }

    return ParsedPlaylist(name: name, tracks: tracks);
  }
}
