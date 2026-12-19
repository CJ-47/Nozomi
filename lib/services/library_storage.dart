import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/player_models.dart';

class LibraryState {
  final List<TrackItem> tracks;
  final List<UserPlaylist> playlists;
  final List<String> watchedFolders;
  final String themeMode;

  const LibraryState({
    required this.tracks,
    required this.playlists,
    this.watchedFolders = const [],
    this.themeMode = 'dark',
  });
}

class LibraryStorage {
  Directory? _resolvedBaseDir;

  LibraryStorage({Directory? baseDirectory}) : _resolvedBaseDir = baseDirectory;

  Future<Directory> _getBaseDir() async {
    if (_resolvedBaseDir != null) return _resolvedBaseDir!;

    if (Platform.isAndroid || Platform.isIOS) {
      final supportDir = await getApplicationSupportDirectory();
      _resolvedBaseDir = Directory(p.join(supportDir.path, 'Nozomi'));
      return _resolvedBaseDir!;
    }

    _resolvedBaseDir = _resolveDefaultBaseDir();
    return _resolvedBaseDir!;
  }

  static Directory _resolveDefaultBaseDir() {
    final appData = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['APPDATA'] ??
        Platform.environment['HOME'];
    if (appData != null && appData.isNotEmpty) {
      return Directory(p.join(appData, 'LyricFlow'));
    }
    return Directory(p.join(Directory.systemTemp.path, 'LyricFlow'));
  }

  Future<File> get _libraryFile async =>
      File(p.join((await _getBaseDir()).path, 'library.json'));

  Future<Directory> get _lyricsCacheDir async =>
      Directory(p.join((await _getBaseDir()).path, 'lyrics_cache'));

  Future<LibraryState> loadLibrary() async {
    try {
      final file = await _libraryFile;
      if (!await file.exists()) {
        return const LibraryState(tracks: [], playlists: []);
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;

      final tracks = (decoded['tracks'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TrackItem.fromJson)
          .toList();

      final playlists = (decoded['playlists'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(UserPlaylist.fromJson)
          .toList();

      final watchedFolders =
          (decoded['watchedFolders'] as List<dynamic>? ?? const [])
              .whereType<String>()
              .toList();

      final themeMode = decoded['themeMode'] == 'light' ? 'light' : 'dark';

      return LibraryState(
        tracks: tracks,
        playlists: playlists,
        watchedFolders: watchedFolders,
        themeMode: themeMode,
      );
    } catch (_) {
      return const LibraryState(tracks: [], playlists: []);
    }
  }

  Future<void> saveLibrary(
    List<TrackItem> tracks,
    List<UserPlaylist> playlists, {
    List<String> watchedFolders = const [],
    String? themeMode,
  }) async {
    final base = await _getBaseDir();
    await base.create(recursive: true);
    final payload = jsonEncode({
      'tracks': tracks.map((t) => t.toJson()).toList(),
      'playlists': playlists.map((pl) => pl.toJson()).toList(),
      'watchedFolders': watchedFolders,
      if (themeMode != null) 'themeMode': themeMode,
    });
    final file = await _libraryFile;
    await file.writeAsString(payload);
  }

  String _cacheFileNameForTrack(String trackPath) {
    // Deterministic FNV-1a 64-bit hex key safe for Windows filenames.
    var hash = 0xcbf29ce484222325;
    for (final unit in utf8.encode(trackPath.toLowerCase())) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    final hex = hash.toRadixString(16).padLeft(16, '0');
    return '$hex.json';
  }

  Future<Map<String, dynamic>?> readCachedLyrics(String trackPath) async {
    try {
      final cacheDir = await _lyricsCacheDir;
      final file = File(p.join(cacheDir.path, _cacheFileNameForTrack(trackPath)));
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> writeCachedLyrics({
    required String trackPath,
    required String rawText,
    required bool isSynced,
    required String sourceLabel,
  }) async {
    final cacheDir = await _lyricsCacheDir;
    await cacheDir.create(recursive: true);
    final file = File(p.join(cacheDir.path, _cacheFileNameForTrack(trackPath)));
    await file.writeAsString(
      jsonEncode({
        'rawText': rawText,
        'isSynced': isSynced,
        'sourceLabel': sourceLabel,
      }),
    );
  }

  Future<void> deleteCachedLyrics(String trackPath) async {
    final cacheDir = await _lyricsCacheDir;
    final file = File(p.join(cacheDir.path, _cacheFileNameForTrack(trackPath)));
    if (await file.exists()) {
      await file.delete();
    }
  }
}
