import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import 'models/player_models.dart';
import 'services/artwork_service.dart';
import 'services/audio_player_adapter.dart';
import 'services/library_storage.dart';
import 'services/lyrics_service.dart';
import 'services/playlist_io.dart';
import 'theme/app_theme.dart';
import 'widgets/lyrics_stage.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const SpotifyLyricsApp());
}

class SpotifyLyricsApp extends StatefulWidget {
  final AudioPlayerAdapter? playerAdapter;
  final LibraryStorage? storage;
  final LyricsService? lyricsService;
  final ThemeMode initialThemeMode;

  const SpotifyLyricsApp({
    super.key,
    this.playerAdapter,
    this.storage,
    this.lyricsService,
    this.initialThemeMode = ThemeMode.dark,
  });

  @override
  State<SpotifyLyricsApp> createState() => _SpotifyLyricsAppState();
}

class _SpotifyLyricsAppState extends State<SpotifyLyricsApp> {
  static const _windowIconChannel = MethodChannel('nozomi/window_icon');
  late ThemeMode _themeMode;

  @override
  void initState() {
    super.initState();
    _themeMode = widget.initialThemeMode;
    _syncWindowIcon(_themeMode);
  }

  Future<void> _syncWindowIcon(ThemeMode mode) async {
    final isDark = mode == ThemeMode.dark;
    if (Platform.isAndroid) {
      final colors = isDark ? AppThemeColors.dark : AppThemeColors.light;
      SystemChrome.setSystemUIOverlayStyle(
        SystemUiOverlayStyle(
          statusBarColor: colors.scaffoldBackground,
          statusBarIconBrightness:
              isDark ? Brightness.light : Brightness.dark,
          systemNavigationBarColor: colors.bottomBarBackground,
          systemNavigationBarIconBrightness:
              isDark ? Brightness.light : Brightness.dark,
        ),
      );
      return;
    }
    if (!Platform.isWindows) return;
    try {
      await _windowIconChannel.invokeMethod('setDarkIcon', isDark);
    } catch (_) {
      // Ignore in widget tests or if platform channel is unavailable.
    }
  }

  void _toggleTheme() {
    setState(() {
      _themeMode =
          _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
    _syncWindowIcon(_themeMode);
  }

  void _setThemeMode(ThemeMode mode) {
    if (_themeMode != mode) {
      setState(() => _themeMode = mode);
    }
    _syncWindowIcon(mode);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nozomi',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: _themeMode,
      home: PlayerShell(
        playerAdapter: widget.playerAdapter,
        storage: widget.storage,
        lyricsService: widget.lyricsService,
        themeMode: _themeMode,
        onToggleTheme: _toggleTheme,
        onThemeLoaded: _setThemeMode,
      ),
    );
  }
}

class PlayerShell extends StatefulWidget {
  final AudioPlayerAdapter? playerAdapter;
  final LibraryStorage? storage;
  final LyricsService? lyricsService;
  final ThemeMode themeMode;
  final VoidCallback? onToggleTheme;
  final ValueChanged<ThemeMode>? onThemeLoaded;

  const PlayerShell({
    super.key,
    this.playerAdapter,
    this.storage,
    this.lyricsService,
    this.themeMode = ThemeMode.dark,
    this.onToggleTheme,
    this.onThemeLoaded,
  });

  @override
  State<PlayerShell> createState() => _PlayerShellState();
}

class _PlayerShellState extends State<PlayerShell> {
  static const Set<String> _audioExtensions = {
    '.mp3',
    '.flac',
    '.wav',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.wma',
  };

  static const List<Color> _palette = [
    Color(0xFF1E3264),
    Color(0xFF503750),
    Color(0xFF1E5128),
    Color(0xFF7D2E2E),
    Color(0xFF2B4C7E),
    Color(0xFF6B4226),
  ];

  late final AudioPlayerAdapter _player;
  late final LibraryStorage _storage;
  late final LyricsService _lyricsService;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Random _random = Random();

  // Library & Playlists
  List<TrackItem> _library = [];
  List<UserPlaylist> _playlists = [];
  List<String> _watchedFolders = [];
  bool _isRefreshingFolders = false;
  String? _selectedPlaylistId; // null => "All Songs" or selected folder
  String? _selectedFolderPath; // null => "All Songs" (Master Playlist)
  String? _selectedArtist;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  String _globalSearchQuery = '';
  String _globalSearchFilter = 'all';
  final TextEditingController _globalSearchController = TextEditingController();

  // Active playback queue & state
  List<TrackItem> _queue = [];
  TrackItem? _currentTrack;
  Uint8List? _currentArtworkBytes;
  final Map<String, Uint8List?> _artworkCache = {};
  final Set<String> _artworkLoading = {};
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double? _draggingSliderMs;
  double _volume = 80.0;
  double _lastNonZeroVolume = 80.0;
  bool _shuffleEnabled = false;
  PlaybackRepeatMode _repeatMode = PlaybackRepeatMode.off;

  // Lyrics & Layout state
  LyricsData? _lyricsData;
  int _activeLyricIndex = 0;
  bool _isLoadingLyrics = false;
  String _lyricsStatus = 'Play a song to view synced lyrics';
  bool _showLyricsPanel = true;
  bool _expandLyrics = false;
  int _mobileTabIndex = 0;
  String _desktopView = 'songs';
  Color _backdropColor = const Color(0xFF1E3264);
  final GlobalKey _lyricsStageKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _player = widget.playerAdapter ?? MediaKitAudioPlayer();
    _storage = widget.storage ?? LibraryStorage();
    _lyricsService = widget.lyricsService ?? LyricsService(storage: _storage);

    _player.setVolume(_volume);
    _bindPlayerStreams();
    _loadSavedLibrary();
    if (Platform.isAndroid || Platform.isWindows) {
      _initAndroidMediaNotification();
    }
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _requestAndroidStoragePermission();
      });
    }
  }

  static const _mediaNotificationChannel =
      MethodChannel('nozomi/media_notification');

  void _initAndroidMediaNotification() {
    _mediaNotificationChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'previous':
          _playPrevious();
          break;
        case 'playOrPause':
          await _player.playOrPause();
          break;
        case 'pause':
          await _player.pause();
          break;
        case 'next':
          _playNext();
          break;
      }
    });
  }

  Future<void> _syncAndroidNotification() async {
    if (!Platform.isAndroid && !Platform.isWindows) return;
    final track = _currentTrack;
    try {
      if (track == null) {
        await _mediaNotificationChannel.invokeMethod('clear');
        return;
      }
      await _mediaNotificationChannel.invokeMethod('update', {
        'title': track.title,
        'artist': track.artist,
        'isPlaying': _isPlaying,
        'artwork': _currentArtworkBytes,
      });
    } catch (_) {
      // Ignore if platform channel is unavailable.
    }
  }

  Future<bool> _requestAndroidStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      const channel = MethodChannel('nozomi/permissions');
      final granted = await channel.invokeMethod<bool>('requestStoragePermission');
      return granted ?? true;
    } catch (_) {
      return true;
    }
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
  }

  void _bindPlayerStreams() {
    _subscriptions.add(
      _player.playingStream.listen((playing) {
        if (mounted) {
          setState(() => _isPlaying = playing);
          _syncAndroidNotification();
        }
      }),
    );

    _subscriptions.add(
      _player.positionStream.listen((pos) {
        if (!mounted) return;
        setState(() => _position = pos);
        _syncLyricLine(pos);
      }),
    );

    _subscriptions.add(
      _player.durationStream.listen((dur) {
        if (mounted) setState(() => _duration = dur);
      }),
    );

    _subscriptions.add(
      _player.completedStream.listen((completed) {
        if (mounted && completed) {
          _handleTrackCompleted();
        }
      }),
    );
  }

  Future<void> _loadSavedLibrary() async {
    final saved = await _storage.loadLibrary();
    if (!mounted) return;
    setState(() {
      _library = saved.tracks;
      _playlists = saved.playlists;
      _watchedFolders = List<String>.from(saved.watchedFolders);
      _queue = List<TrackItem>.from(_library);
    });
    widget.onThemeLoaded?.call(
      saved.themeMode == 'light' ? ThemeMode.light : ThemeMode.dark,
    );
  }

  Future<void> _persistLibrary({ThemeMode? overrideThemeMode}) async {
    final mode = overrideThemeMode ?? widget.themeMode;
    await _storage.saveLibrary(
      _library,
      _playlists,
      watchedFolders: _watchedFolders,
      themeMode: mode == ThemeMode.light ? 'light' : 'dark',
    );
  }

  Future<void> _toggleThemeAndPersist() async {
    final nextMode =
        widget.themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    widget.onToggleTheme?.call();
    await _persistLibrary(overrideThemeMode: nextMode);
  }

  @override
  void dispose() {
    if (Platform.isAndroid || Platform.isWindows) {
      _mediaNotificationChannel.setMethodCallHandler(null);
      unawaited(_mediaNotificationChannel.invokeMethod('clear').catchError((_) {}));
    }
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _searchController.dispose();
    _globalSearchController.dispose();
    _player.dispose();
    super.dispose();
  }

  UserPlaylist? get _selectedPlaylist {
    if (_selectedPlaylistId == null) return null;
    for (final playlist in _playlists) {
      if (playlist.id == _selectedPlaylistId) return playlist;
    }
    return null;
  }

  List<TrackItem> _tracksInFolder(String folderPath) {
    return _library.where((t) => p.isWithin(folderPath, t.path)).toList();
  }

  List<TrackItem> get _tracksInSelectedView {
    final playlist = _selectedPlaylist;
    if (playlist != null) {
      final byPath = {for (final track in _library) track.path: track};
      return playlist.trackPaths
          .map((path) => byPath[path])
          .whereType<TrackItem>()
          .toList();
    }
    if (_selectedFolderPath != null) {
      return _tracksInFolder(_selectedFolderPath!);
    }
    return _library;
  }

  List<TrackItem> get _filteredTracks {
    final base = _tracksInSelectedView;
    final query = _searchQuery.trim().toLowerCase();
    if (query.isEmpty) return base;
    return base
        .where(
          (t) =>
              t.title.toLowerCase().contains(query) ||
              t.artist.toLowerCase().contains(query),
        )
        .toList();
  }

  Color _colorForKey(String key) {
    return _palette[key.hashCode.abs() % _palette.length];
  }

  Future<void> _pickAudioFiles({String? targetPlaylistId}) async {
    if (Platform.isAndroid && !await _requestAndroidStoragePermission()) {
      _showToast('Storage permission needed to add music files.');
      return;
    }

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions:
            _audioExtensions.map((ext) => ext.substring(1)).toList(),
        allowMultiple: true,
      );
      if (result == null) return;

      final paths = result.files.map((f) => f.path).whereType<String>().toList();
      await _importAudioPaths(paths, targetPlaylistId: targetPlaylistId);
    } catch (_) {
      _showToast('Storage permission error while adding music files.');
    }
  }

  Future<List<String>> _scanAudioFilesInDirectory(Directory dir) async {
    final paths = <String>[];
    if (!await dir.exists()) return paths;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File &&
          _audioExtensions.contains(p.extension(entity.path).toLowerCase())) {
        paths.add(entity.path);
      }
    }
    paths.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return paths;
  }

  Future<void> _openManageFoldersDialog({String? targetPlaylistId}) async {
    if (Platform.isAndroid && !await _requestAndroidStoragePermission()) {
      _showToast('Storage permission needed to import music folders.');
      return;
    }
    if (!mounted) return;

    final pendingFolders = List<String>.from(_watchedFolders);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Music Folders'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Add multiple folders to rotate between them and sync with All Songs.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppThemeColors.of(ctx).textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                if (pendingFolders.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('No folders added yet.'),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: pendingFolders.length,
                      itemBuilder: (ctx, i) {
                        final folder = pendingFolders[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.folder_outlined, size: 20),
                          title: Text(
                            p.basename(folder),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            folder,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: IconButton(
                            tooltip: 'Remove folder',
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () {
                              setDialogState(() {
                                pendingFolders.removeAt(i);
                              });
                            },
                          ),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () async {
                    try {
                      final dirPath = await FilePicker.platform.getDirectoryPath(
                        dialogTitle: 'Select Music Folder',
                      );
                      if (dirPath != null &&
                          !pendingFolders.contains(dirPath)) {
                        setDialogState(() {
                          pendingFolders.add(dirPath);
                        });
                      }
                    } catch (_) {
                      _showToast('Storage permission error while picking folder.');
                    }
                  },
                  icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                  label: const Text('Add Folder'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Sync Folders'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    setState(() {
      _watchedFolders = pendingFolders;
      if (_selectedFolderPath != null &&
          !_watchedFolders.contains(_selectedFolderPath)) {
        _selectedFolderPath = null;
      }
    });

    if (pendingFolders.isEmpty) {
      await _persistLibrary();
      return;
    }

    setState(() => _isRefreshingFolders = true);
    try {
      final allPaths = <String>[];
      for (final folderPath in pendingFolders) {
        allPaths.addAll(await _scanAudioFilesInDirectory(Directory(folderPath)));
      }
      final addedCount = await _importAudioPaths(
        allPaths,
        targetPlaylistId: targetPlaylistId,
      );
      if (mounted) {
        _showToast(
          addedCount > 0
              ? 'Synced ${pendingFolders.length} folder${pendingFolders.length == 1 ? '' : 's'} ($addedCount new song${addedCount == 1 ? '' : 's'}).'
              : 'Synced ${pendingFolders.length} folder${pendingFolders.length == 1 ? '' : 's'}.',
        );
      }
    } catch (_) {
      if (mounted) {
        _showToast('Storage permission error while scanning folders.');
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshingFolders = false);
      }
    }
  }

  void _rotateFolderView(int delta) {
    if (_watchedFolders.isEmpty) return;
    final views = <String?>[null, ..._watchedFolders];
    final currentIndex =
        _selectedPlaylistId != null ? 0 : views.indexOf(_selectedFolderPath);
    final safeIndex = currentIndex < 0 ? 0 : currentIndex;
    final nextIndex = (safeIndex + delta + views.length) % views.length;
    setState(() {
      _selectedPlaylistId = null;
      _selectedFolderPath = views[nextIndex];
    });
  }

  Future<void> _refreshWatchedFolders() async {
    if (_isRefreshingFolders) return;
    if (Platform.isAndroid && !await _requestAndroidStoragePermission()) {
      _showToast('Storage permission needed to refresh music folders.');
      return;
    }

    final foldersToScan = _watchedFolders.isNotEmpty
        ? List<String>.from(_watchedFolders)
        : _library.map((t) => p.dirname(t.path)).toSet().toList();

    if (foldersToScan.isEmpty) {
      _showToast('No folders to refresh. Import a folder first.');
      return;
    }

    setState(() => _isRefreshingFolders = true);
    try {
      final allPaths = <String>[];
      for (final folderPath in foldersToScan) {
        allPaths.addAll(await _scanAudioFilesInDirectory(Directory(folderPath)));
      }
      final addedCount = await _importAudioPaths(
        allPaths,
        targetPlaylistId: _selectedPlaylistId,
      );
      if (mounted) {
        _showToast(
          addedCount > 0
              ? 'Added $addedCount new song${addedCount == 1 ? '' : 's'}.'
              : 'Library is up to date.',
        );
      }
    } catch (_) {
      if (mounted) {
        _showToast('Storage permission error while refreshing folders.');
      }
    } finally {
      if (mounted) {
        setState(() => _isRefreshingFolders = false);
      }
    }
  }

  Future<int> _importAudioPaths(
    List<String> paths, {
    String? targetPlaylistId,
  }) async {
    if (paths.isEmpty) return 0;

    final existingByPath = {for (final t in _library) t.path: t};
    final newlyAdded = <TrackItem>[];

    for (final filePath in paths) {
      if (!existingByPath.containsKey(filePath)) {
        final item = LyricsService.trackFromFilePath(filePath);
        existingByPath[filePath] = item;
        newlyAdded.add(item);
      }
    }

    setState(() {
      _library = [..._library, ...newlyAdded];

      if (targetPlaylistId != null) {
        _playlists = _playlists.map((pl) {
          if (pl.id != targetPlaylistId) return pl;
          final existing = pl.trackPaths.toSet();
          final toAppend =
              paths.where((path) => !existing.contains(path)).toList();
          return pl.copyWith(trackPaths: [...pl.trackPaths, ...toAppend]);
        }).toList();
      }
      if (_queue.isEmpty) {
        _queue = List<TrackItem>.from(_tracksInSelectedView);
      }
    });

    await _persistLibrary();
    return newlyAdded.length;
  }

  Future<void> _createPlaylistDialog() async {
    final name = await showDialog<String>(
      context: context,
      builder: (context) => const _TextPromptDialog(
        title: 'New Playlist',
        hintText: 'e.g., Late Night Chill',
        confirmLabel: 'Create',
      ),
    );

    if (name == null || name.trim().isEmpty) return;

    final newPlaylist = UserPlaylist(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      name: name.trim(),
      trackPaths: const [],
    );

    setState(() {
      _playlists = [..._playlists, newPlaylist];
      _selectedPlaylistId = newPlaylist.id;
    });
    await _persistLibrary();
  }

  Future<void> _savePlaylistToFile(UserPlaylist playlist) async {
    try {
      final safeFileName =
          playlist.name.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_').trim();
      final baseName = safeFileName.isEmpty ? 'playlist' : safeFileName;
      final tracksByPath = {for (final t in _library) t.path: t};

      if (Platform.isAndroid || Platform.isIOS) {
        final content = PlaylistIO.serializeM3u(playlist, tracksByPath);
        final bytes = Uint8List.fromList(utf8.encode(content));
        final outputPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Save Playlist',
          fileName: '$baseName.m3u8',
          type: FileType.any,
          bytes: bytes,
        );
        if (outputPath == null) return;
        _showToast('Saved "${playlist.name}"');
        return;
      }

      final outputPath = await FilePicker.platform.saveFile(
        dialogTitle: 'Save Playlist',
        fileName: '$baseName.m3u8',
        type: FileType.custom,
        allowedExtensions: const ['m3u8'],
      );
      if (outputPath == null) return;

      final targetPath = p.extension(outputPath).toLowerCase() == '.m3u8'
          ? outputPath
          : '$outputPath.m3u8';
      final content = PlaylistIO.serializeM3u(playlist, tracksByPath);

      await File(targetPath).writeAsString(content);

      if (!mounted) return;
      _showToast('Saved "${playlist.name}" to ${p.basename(targetPath)}');
    } catch (_) {
      _showToast('Could not save playlist to the selected location.');
    }
  }

  Future<void> _loadPlaylistFromFile() async {
    try {
      final useAnyType = Platform.isAndroid || Platform.isIOS;
      final result = await FilePicker.platform.pickFiles(
        dialogTitle: 'Load Playlist',
        type: useAnyType ? FileType.any : FileType.custom,
        allowedExtensions: useAnyType ? null : const ['m3u8'],
        withData: useAnyType,
      );
      if (result == null || result.files.isEmpty) return;

      final picked = result.files.single;
      final ext = p.extension(picked.name).toLowerCase();
      if (ext != '.m3u8') {
        _showToast('Only .m3u8 playlist files are supported.');
        return;
      }

      final filePath = picked.path;
      final raw = picked.bytes != null
          ? utf8.decode(picked.bytes!)
          : (filePath != null ? await File(filePath).readAsString() : null);
      if (raw == null) {
        _showToast('Could not read the selected playlist file.');
        return;
      }

      final parsed = PlaylistIO.parsePlaylistContent(
        raw,
        filePath: filePath ?? picked.name,
      );

      final existingByPath = {for (final t in _library) t.path: t};
      final newlyAdded = <TrackItem>[];
      for (final track in parsed.tracks) {
        if (!existingByPath.containsKey(track.path)) {
          existingByPath[track.path] = track;
          newlyAdded.add(track);
        }
      }

      final newPlaylist = UserPlaylist(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        name: parsed.name,
        trackPaths: parsed.tracks.map((t) => t.path).toList(),
      );

      setState(() {
        _library = [..._library, ...newlyAdded];
        _playlists = [..._playlists, newPlaylist];
        _selectedPlaylistId = newPlaylist.id;
        _selectedFolderPath = null;
      });
      await _persistLibrary();

      if (!mounted) return;
      _showToast(
        'Loaded "${newPlaylist.name}" (${newPlaylist.trackPaths.length} songs)',
      );
    } catch (_) {
      _showToast('Could not load the selected playlist file.');
    }
  }

  Future<void> _renamePlaylistDialog(UserPlaylist playlist) async {
    final newName = await showDialog<String>(
      context: context,
      builder: (context) => _TextPromptDialog(
        title: 'Rename Playlist',
        initialValue: playlist.name,
        confirmLabel: 'Save',
      ),
    );

    final trimmed = newName?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == playlist.name) return;

    setState(() {
      _playlists = _playlists
          .map((pl) => pl.id == playlist.id ? pl.copyWith(name: trimmed) : pl)
          .toList();
    });
    await _persistLibrary();
  }

  Future<void> _deletePlaylist(UserPlaylist playlist) async {
    setState(() {
      _playlists = _playlists.where((pl) => pl.id != playlist.id).toList();
      if (_selectedPlaylistId == playlist.id) {
        _selectedPlaylistId = null;
      }
    });
    await _persistLibrary();
  }

  Future<void> _addTrackToPlaylist(TrackItem track, String playlistId) async {
    bool changed = false;
    setState(() {
      _playlists = _playlists.map((pl) {
        if (pl.id != playlistId) return pl;
        if (pl.trackPaths.contains(track.path)) return pl;
        changed = true;
        return pl.copyWith(trackPaths: [...pl.trackPaths, track.path]);
      }).toList();
    });

    if (changed) {
      await _persistLibrary();
    }
  }

  Future<void> _removeTrackFromCurrentView(TrackItem track) async {
    if (_selectedPlaylistId == null) {
      setState(() {
        _library = _library.where((t) => t.path != track.path).toList();
        _playlists = _playlists
            .map(
              (pl) => pl.copyWith(
                trackPaths:
                    pl.trackPaths.where((path) => path != track.path).toList(),
              ),
            )
            .toList();
        _queue = _queue.where((t) => t.path != track.path).toList();
      });
    } else {
      final targetId = _selectedPlaylistId!;
      setState(() {
        _playlists = _playlists.map((pl) {
          if (pl.id != targetId) return pl;
          return pl.copyWith(
            trackPaths:
                pl.trackPaths.where((path) => path != track.path).toList(),
          );
        }).toList();
        _queue = _queue.where((t) => t.path != track.path).toList();
      });
    }
    await _persistLibrary();
  }

  Future<void> _confirmAndClearCurrentView() async {
    final playlist = _selectedPlaylist;
    final count = _tracksInSelectedView.length;
    if (count == 0) return;

    final colors = AppThemeColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: colors.dialogBackground,
        title: Text(playlist == null ? 'Delete All Songs?' : 'Clear Playlist?'),
        content: Text(
          playlist == null
              ? 'Remove all $count songs from your library?'
              : 'Remove all $count songs from "${playlist.name}"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete All'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (_selectedPlaylistId == null) {
      setState(() {
        _library = [];
        _playlists = _playlists
            .map((pl) => pl.copyWith(trackPaths: const []))
            .toList();
        _queue = [];
      });
    } else {
      final targetId = _selectedPlaylistId!;
      setState(() {
        _playlists = _playlists.map((pl) {
          if (pl.id != targetId) return pl;
          return pl.copyWith(trackPaths: const []);
        }).toList();
        _queue = [];
      });
    }
    await _persistLibrary();
    _showToast('Cleared all songs');
  }

  Future<void> _reorderTracks(int oldIndex, int newIndex) async {
    if (newIndex > oldIndex) {
      newIndex -= 1;
    }
    if (oldIndex == newIndex) return;

    final viewTracks = _tracksInSelectedView;
    if (oldIndex < 0 ||
        oldIndex >= viewTracks.length ||
        newIndex < 0 ||
        newIndex >= viewTracks.length) {
      return;
    }

    if (_selectedPlaylistId == null) {
      setState(() {
        final updated = List<TrackItem>.from(_library);
        final moved = updated.removeAt(oldIndex);
        updated.insert(newIndex, moved);
        _library = updated;
        _queue = List<TrackItem>.from(_library);
      });
    } else {
      final targetId = _selectedPlaylistId!;
      final reordered = List<TrackItem>.from(viewTracks);
      final moved = reordered.removeAt(oldIndex);
      reordered.insert(newIndex, moved);
      final newPaths = reordered.map((t) => t.path).toList();

      setState(() {
        _playlists = _playlists.map((pl) {
          if (pl.id != targetId) return pl;
          return pl.copyWith(trackPaths: newPaths);
        }).toList();
        _queue = reordered;
      });
    }

    await _persistLibrary();
  }

  Future<void> _playTrack(
    TrackItem track, {
    List<TrackItem>? queueSource,
  }) async {
    setState(() {
      if (queueSource != null) {
        _queue = List<TrackItem>.from(queueSource);
      } else if (_queue.isEmpty) {
        _queue = List<TrackItem>.from(_tracksInSelectedView);
      }
      _currentTrack = track;
      _currentArtworkBytes = null;
      _backdropColor = _colorForKey(track.title);
      _position = Duration.zero;
      _duration = Duration.zero;
      _lyricsData = null;
      _activeLyricIndex = 0;
      _isLoadingLyrics = true;
      _lyricsStatus = 'Loading lyrics...';
      if (MediaQuery.sizeOf(context).width < 900) {
        _mobileTabIndex = 1;
      }
    });

    unawaited(_loadArtworkForTrack(track));
    unawaited(_syncAndroidNotification());
    unawaited(_loadLyricsForTrack(track, allowOnlineFallback: true));
    await _player.open(track.path);
  }

  Future<void> _loadArtworkForTrack(TrackItem track) async {
    if (_artworkCache.containsKey(track.path)) {
      if (mounted && _currentTrack?.path == track.path) {
        setState(() => _currentArtworkBytes = _artworkCache[track.path]);
        unawaited(_syncAndroidNotification());
      }
      return;
    }
    final bytes = await ArtworkService.extractArtwork(track.path);
    _artworkCache[track.path] = bytes;
    if (!mounted || _currentTrack?.path != track.path) return;
    setState(() => _currentArtworkBytes = bytes);
    unawaited(_syncAndroidNotification());
  }

  void _ensureTrackArtwork(String path) {
    if (_artworkCache.containsKey(path) || _artworkLoading.contains(path)) {
      return;
    }
    _artworkLoading.add(path);
    ArtworkService.extractArtwork(path).then((bytes) {
      _artworkLoading.remove(path);
      if (!mounted) return;
      setState(() => _artworkCache[path] = bytes);
    });
  }

  Future<void> _loadLyricsForTrack(
    TrackItem track, {
    required bool allowOnlineFallback,
  }) async {
    setState(() {
      _isLoadingLyrics = true;
      _lyricsStatus = allowOnlineFallback
          ? 'Checking local lyrics & cache...'
          : 'Checking local lyrics...';
    });

    final loaded = await _lyricsService.loadLyrics(
      track,
      allowOnlineFallback: allowOnlineFallback,
    );

    if (!mounted || _currentTrack?.path != track.path) return;

    if (loaded != null && loaded.isNotEmpty) {
      setState(() {
        _lyricsData = loaded;
        _isLoadingLyrics = false;
        _activeLyricIndex = 0;
        _lyricsStatus = '';
      });
      _syncLyricLine(_position);
    } else {
      setState(() {
        _lyricsData = null;
        _isLoadingLyrics = false;
        _lyricsStatus =
            'No lyrics found for "${track.title}".\nPlace a matching .lrc file next to the song, load one below, or paste lyrics.';
      });
    }
  }

  Future<void> _loadLrcFileForCurrentTrack() async {
    final track = _currentTrack;
    if (track == null) return;

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['lrc', 'txt'],
    );
    final filePath = result?.files.single.path;
    if (filePath == null) return;

    final raw = await File(filePath).readAsString();
    final saved = await _lyricsService.saveCustomLyrics(
      track,
      raw,
      sourceLabel: 'Imported (${p.basename(filePath)})',
    );

    if (!mounted || _currentTrack?.path != track.path) return;
    setState(() {
      _lyricsData = saved.isNotEmpty ? saved : null;
      _activeLyricIndex = 0;
      _lyricsStatus =
          saved.isEmpty ? 'The selected file did not contain readable lyrics.' : '';
    });
    _syncLyricLine(_position);
  }

  Future<void> _openEditLyricsDialog() async {
    final track = _currentTrack;
    if (track == null) return;

    final existingRaw = _lyricsData?.lines
            .map(
              (line) => _lyricsData!.isSynced
                  ? '[${_formatDuration(line.timestamp)}.${(line.timestamp.inMilliseconds % 1000).toString().padLeft(3, '0')}] ${line.text}'
                  : line.text,
            )
            .join('\n') ??
        '';

    final updatedText = await showDialog<String>(
      context: context,
      builder: (context) => _TextPromptDialog(
        title: 'Lyrics for ${track.title}',
        initialValue: existingRaw,
        hintText:
            'Paste .lrc timestamps (e.g. [00:12.50]First line) or plain lyrics...',
        confirmLabel: 'Save',
        maxLines: 14,
        dialogWidth: 480,
      ),
    );

    if (updatedText == null) return;

    if (updatedText.trim().isEmpty) {
      await _storage.deleteCachedLyrics(track.path);
      if (!mounted || _currentTrack?.path != track.path) return;
      setState(() {
        _lyricsData = null;
        _lyricsStatus = 'Cleared saved lyrics.';
      });
      return;
    }

    final saved = await _lyricsService.saveCustomLyrics(
      track,
      updatedText,
      sourceLabel: 'Custom Lyrics',
    );
    if (!mounted || _currentTrack?.path != track.path) return;
    setState(() {
      _lyricsData = saved.isNotEmpty ? saved : null;
      _activeLyricIndex = 0;
      _lyricsStatus = saved.isEmpty ? 'No lyrics entered.' : '';
    });
    _syncLyricLine(_position);
  }

  void _handleTrackCompleted() {
    final track = _currentTrack;
    if (track == null) return;

    if (_repeatMode == PlaybackRepeatMode.one) {
      setState(() {
        _position = Duration.zero;
        _activeLyricIndex = 0;
      });
      _player.open(track.path);
      return;
    }

    _playNext(fromAutoAdvance: true);
  }

  void _playNext({bool fromAutoAdvance = false}) {
    if (_queue.isEmpty) return;

    if (_shuffleEnabled && _queue.length > 1) {
      final currentIndex = _queue.indexOf(_currentTrack!);
      var nextIndex = _random.nextInt(_queue.length);
      if (nextIndex == currentIndex) {
        nextIndex = (nextIndex + 1) % _queue.length;
      }
      _playTrack(_queue[nextIndex]);
      return;
    }

    final currentIndex =
        _currentTrack == null ? -1 : _queue.indexOf(_currentTrack!);
    final nextIndex = currentIndex + 1;

    if (nextIndex < _queue.length) {
      _playTrack(_queue[nextIndex]);
    } else if (_repeatMode == PlaybackRepeatMode.all || !fromAutoAdvance) {
      _playTrack(_queue.first);
    } else if (fromAutoAdvance && mounted) {
      setState(() => _mobileTabIndex = 0);
    }
  }

  void _playPrevious() {
    if (_queue.isEmpty) return;
    if (_position > const Duration(seconds: 3)) {
      _player.seek(Duration.zero);
      return;
    }

    final currentIndex =
        _currentTrack == null ? 0 : _queue.indexOf(_currentTrack!);
    final prevIndex = currentIndex > 0 ? currentIndex - 1 : _queue.length - 1;
    _playTrack(_queue[prevIndex]);
  }

  void _seekRelative(Duration delta) {
    final targetMs = (_position + delta).inMilliseconds;
    final maxMs = _duration.inMilliseconds;
    final clampedMs = maxMs > 0 ? targetMs.clamp(0, maxMs) : max(0, targetMs);
    _player.seek(Duration(milliseconds: clampedMs));
  }

  void _syncLyricLine(Duration pos) {
    final lyrics = _lyricsData;
    if (lyrics == null || !lyrics.isSynced || lyrics.isEmpty) return;

    final lines = lyrics.lines;
    int newIndex = 0;
    for (int i = 0; i < lines.length; i++) {
      if (pos >= lines[i].timestamp) {
        newIndex = i;
      } else {
        break;
      }
    }

    if (newIndex != _activeLyricIndex) {
      setState(() => _activeLyricIndex = newIndex);
    }
  }

  void _cycleRepeatMode() {
    setState(() {
      _repeatMode = switch (_repeatMode) {
        PlaybackRepeatMode.off => PlaybackRepeatMode.all,
        PlaybackRepeatMode.all => PlaybackRepeatMode.one,
        PlaybackRepeatMode.one => PlaybackRepeatMode.off,
      };
    });
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _handleAndroidBackPress(bool isMobile) async {
    if (_expandLyrics) {
      setState(() => _expandLyrics = false);
      return;
    }
    if (isMobile && _mobileTabIndex != 0) {
      setState(() => _mobileTabIndex = 0);
      return;
    }
    if (Platform.isAndroid) {
      try {
        await _mediaNotificationChannel.invokeMethod('moveToBackground');
      } catch (_) {
        // Ignore if platform channel is unavailable.
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isMobile = size.width < 900 || size.height < 520;
    final content = isMobile
        ? _buildMobileScaffold()
        : Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                    child: Row(
                      children: [
                        _buildSidebar(),
                        const SizedBox(width: 8),
                        if (!_expandLyrics) ...[
                          if (_showLyricsPanel) ...[
                            Expanded(flex: 5, child: _buildLyricsStageWidget()),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            flex: 4,
                            child: switch (_desktopView) {
                              'artists' => _buildArtistsView(),
                              'search' => _buildSearchView(),
                              _ => _buildMainPlaylistView(),
                            },
                          ),
                        ] else
                          Expanded(child: _buildLyricsStageWidget()),
                      ],
                    ),
                  ),
                ),
                _buildBottomPlayerBar(),
              ],
            ),
          );

    return PopScope(
      canPop: !Platform.isAndroid,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_handleAndroidBackPress(isMobile));
      },
      child: content,
    );
  }

  Widget _buildMobileScaffold() {
    final colors = AppThemeColors.of(context);
    final isDark = colors.isDark;
    final size = MediaQuery.sizeOf(context);
    final isLandscape = size.height < 520 && size.width > size.height;

    const tabCount = 5;
    const allTabs = [0, 1, 2, 3, 4];

    NavigationDestination destinationForTab(int tabIndex) {
      return switch (tabIndex) {
        0 => NavigationDestination(
            icon: Icon(Icons.queue_music_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.queue_music, color: colors.accent),
            label: 'Songs',
          ),
        1 => NavigationDestination(
            icon: Icon(Icons.lyrics_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.lyrics, color: colors.accent),
            label: 'Lyrics',
          ),
        2 => NavigationDestination(
            icon: Icon(Icons.library_music_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.library_music, color: colors.accent),
            label: 'Library',
          ),
        3 => NavigationDestination(
            icon: Icon(Icons.person_outline, color: colors.textSecondary),
            selectedIcon: Icon(Icons.person, color: colors.accent),
            label: 'Artists',
          ),
        _ => NavigationDestination(
            icon: Icon(Icons.search_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.search, color: colors.accent),
            label: 'Search',
          ),
      };
    }

    NavigationRailDestination railDestinationForTab(int tabIndex) {
      return switch (tabIndex) {
        0 => NavigationRailDestination(
            icon: Icon(Icons.queue_music_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.queue_music, color: colors.accent),
            label: const Text('Songs'),
          ),
        1 => NavigationRailDestination(
            icon: Icon(Icons.lyrics_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.lyrics, color: colors.accent),
            label: const Text('Lyrics'),
          ),
        2 => NavigationRailDestination(
            icon: Icon(Icons.library_music_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.library_music, color: colors.accent),
            label: const Text('Library'),
          ),
        3 => NavigationRailDestination(
            icon: Icon(Icons.person_outline, color: colors.textSecondary),
            selectedIcon: Icon(Icons.person, color: colors.accent),
            label: const Text('Artists'),
          ),
        _ => NavigationRailDestination(
            icon: Icon(Icons.search_outlined, color: colors.textSecondary),
            selectedIcon: Icon(Icons.search, color: colors.accent),
            label: const Text('Search'),
          ),
      };
    }

    final topBar = Padding(
      padding: isLandscape
          ? const EdgeInsets.fromLTRB(10, 4, 6, 2)
          : const EdgeInsets.fromLTRB(12, 8, 8, 6),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset(
              isDark ? 'assets/dark_icon.png' : 'assets/light_icon..png',
              width: isLandscape ? 22 : 26,
              height: isLandscape ? 22 : 26,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Icon(
                Icons.library_music,
                color: colors.textSecondary,
                size: isLandscape ? 20 : 24,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Nozomi',
              style: TextStyle(
                fontSize: isLandscape ? 15 : 18,
                fontWeight: FontWeight.w800,
                color: colors.textPrimary,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Shuffle',
            visualDensity:
                isLandscape ? VisualDensity.compact : VisualDensity.standard,
            icon: Icon(
              Icons.shuffle,
              size: isLandscape ? 18 : 20,
              color: _shuffleEnabled ? colors.accent : colors.textMuted,
            ),
            onPressed: () => setState(() => _shuffleEnabled = !_shuffleEnabled),
          ),
          IconButton(
            tooltip: switch (_repeatMode) {
              PlaybackRepeatMode.off => 'Repeat: Off',
              PlaybackRepeatMode.all => 'Repeat: All',
              PlaybackRepeatMode.one => 'Repeat: One',
            },
            visualDensity:
                isLandscape ? VisualDensity.compact : VisualDensity.standard,
            icon: Icon(
              _repeatMode == PlaybackRepeatMode.one
                  ? Icons.repeat_one
                  : Icons.repeat,
              size: isLandscape ? 18 : 20,
              color: _repeatMode == PlaybackRepeatMode.off
                  ? colors.textMuted
                  : colors.accent,
            ),
            onPressed: _cycleRepeatMode,
          ),
          IconButton(
            tooltip: isDark
                ? 'Switch to Azure Light Mode'
                : 'Switch to AMOLED Dark Mode',
            visualDensity:
                isLandscape ? VisualDensity.compact : VisualDensity.standard,
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              color: colors.textSecondary,
              size: isLandscape ? 18 : 20,
            ),
            onPressed: _toggleThemeAndPersist,
          ),
        ],
      ),
    );

    final tabContent = IndexedStack(
      index: _mobileTabIndex,
      children: [
        _buildMainPlaylistView(),
        _buildLyricsStageWidget(),
        _buildSidebar(expandWidth: true),
        _buildArtistsView(),
        _buildSearchView(),
      ],
    );

    return Scaffold(
      body: SafeArea(
        bottom: isLandscape,
        child: Column(
          children: [
            topBar,
            Expanded(
              child: isLandscape
                  ? Row(
                      children: [
                        LayoutBuilder(
                          builder: (context, constraints) =>
                              SingleChildScrollView(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: constraints.maxHeight,
                              ),
                              child: IntrinsicHeight(
                                child: NavigationRail(
                                  minWidth: 56,
                                  backgroundColor: colors.bottomBarBackground,
                                  indicatorColor:
                                      colors.accent.withValues(alpha: 0.18),
                                  labelType: NavigationRailLabelType.selected,
                                  selectedIndex: _mobileTabIndex,
                                  onDestinationSelected: (index) =>
                                      setState(() {
                                    _mobileTabIndex = index;
                                    _expandLyrics = false;
                                  }),
                                  destinations: allTabs
                                      .map(railDestinationForTab)
                                      .toList(),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(4, 0, 8, 4),
                            child: tabContent,
                          ),
                        ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: tabContent,
                    ),
            ),
            _buildMobilePlayerBar(colors, isCompact: isLandscape),
          ],
        ),
      ),
      bottomNavigationBar: isLandscape
          ? null
          : GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragEnd: _handleBottomBarSwipe,
              child: NavigationBar(
                height: 62,
                backgroundColor: colors.bottomBarBackground,
                indicatorColor: colors.accent.withValues(alpha: 0.18),
                selectedIndex: _mobileTabIndex,
                onDestinationSelected: (index) => setState(() {
                  _mobileTabIndex = index;
                  _expandLyrics = false;
                }),
                destinations: allTabs.map(destinationForTab).toList(),
              ),
            ),
    );
  }

  void _handleBottomBarSwipe(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < 150) return;

    const tabCount = 5;
    final nextIndex = velocity < 0
        ? (_mobileTabIndex - 1 + tabCount) % tabCount
        : (_mobileTabIndex + 1) % tabCount;

    setState(() {
      _mobileTabIndex = nextIndex;
      _expandLyrics = false;
    });
  }

  Widget _buildSearchView() {
    final colors = AppThemeColors.of(context);
    final query = _globalSearchQuery.trim().toLowerCase();

    final matchingSongs = (_globalSearchFilter == 'all' ||
            _globalSearchFilter == 'songs')
        ? (query.isEmpty
            ? _library
            : _library
                .where(
                  (t) =>
                      t.title.toLowerCase().contains(query) ||
                      t.artist.toLowerCase().contains(query),
                )
                .toList())
        : const <TrackItem>[];

    final artistCounts = <String, int>{};
    for (final t in _library) {
      final name = t.artist.trim().isEmpty ? 'Unknown Artist' : t.artist.trim();
      artistCounts[name] = (artistCounts[name] ?? 0) + 1;
    }
    final matchingArtists = (_globalSearchFilter == 'all' ||
            _globalSearchFilter == 'artists')
        ? (artistCounts.keys
            .where((a) => query.isEmpty || a.toLowerCase().contains(query))
            .toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())))
        : const <String>[];

    final matchingPlaylists = (_globalSearchFilter == 'all' ||
            _globalSearchFilter == 'playlists')
        ? _playlists
            .where((pl) =>
                query.isEmpty || pl.name.toLowerCase().contains(query))
            .toList()
        : const <UserPlaylist>[];

    final hasResults = matchingSongs.isNotEmpty ||
        matchingArtists.isNotEmpty ||
        matchingPlaylists.isNotEmpty;

    Widget filterChip(String value, String label) {
      final selected = _globalSearchFilter == value;
      return ChoiceChip(
        label: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: selected ? colors.accentForeground : colors.textPrimary,
          ),
        ),
        selected: selected,
        selectedColor: colors.accent,
        backgroundColor: colors.elevatedSurface,
        side: BorderSide(color: colors.panelBorder),
        onSelected: (_) => setState(() => _globalSearchFilter = value),
      );
    }

    return Material(
      color: colors.panelBackground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.panelBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Search',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _globalSearchController,
                  onChanged: (val) => setState(() => _globalSearchQuery = val),
                  decoration: InputDecoration(
                    hintText: 'Songs, playlists, or artists...',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _globalSearchQuery.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _globalSearchController.clear();
                              setState(() => _globalSearchQuery = '');
                            },
                          )
                        : null,
                    isDense: true,
                    filled: true,
                    fillColor: colors.inputFill,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  children: [
                    filterChip('all', 'All'),
                    filterChip('songs', 'Songs'),
                    filterChip('playlists', 'Playlists'),
                    filterChip('artists', 'Artists'),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.divider),
          Expanded(
            child: !hasResults
                ? Center(
                    child: Text(
                      query.isEmpty
                          ? 'Add songs or playlists in Library to search.'
                          : 'No results for "$_globalSearchQuery"',
                      style: TextStyle(color: colors.textMuted),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    children: [
                      if (matchingPlaylists.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                          child: Text(
                            'PLAYLISTS',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                        ...matchingPlaylists.map(
                          (pl) => ListTile(
                            leading: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: colors.elevatedSurface,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Icon(
                                Icons.playlist_play,
                                color: colors.accent,
                              ),
                            ),
                            title: Text(
                              pl.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: colors.textPrimary,
                              ),
                            ),
                            subtitle: Text(
                              '${pl.trackPaths.length} songs',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                            onTap: () => setState(() {
                              _selectedPlaylistId = pl.id;
                              _desktopView = 'songs';
                              _mobileTabIndex = 0;
                            }),
                          ),
                        ),
                      ],
                      if (matchingArtists.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                          child: Text(
                            'ARTISTS',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                        ...matchingArtists.map(
                          (artist) => ListTile(
                            leading: CircleAvatar(
                              backgroundColor: colors.elevatedSurface,
                              child: Icon(
                                Icons.person,
                                color: colors.textSecondary,
                              ),
                            ),
                            title: Text(
                              artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: colors.textPrimary,
                              ),
                            ),
                            subtitle: Text(
                              '${artistCounts[artist]} songs',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                            onTap: () => setState(() {
                              _selectedArtist = artist;
                              _desktopView = 'artists';
                              _mobileTabIndex = 3;
                            }),
                          ),
                        ),
                      ],
                      if (matchingSongs.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                          child: Text(
                            'SONGS',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.1,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                        ...matchingSongs.map((track) {
                          final isSelected = track == _currentTrack;
                          return ListTile(
                            leading: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: colors.elevatedSurface,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Icon(
                                isSelected
                                    ? Icons.equalizer
                                    : Icons.music_note,
                                color: isSelected
                                    ? colors.accent
                                    : colors.textSecondary,
                              ),
                            ),
                            title: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: isSelected
                                    ? colors.accent
                                    : colors.textPrimary,
                              ),
                            ),
                            subtitle: Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.textMuted,
                              ),
                            ),
                            onTap: () => _playTrack(
                              track,
                              queueSource: matchingSongs,
                            ),
                          );
                        }),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildArtistsView() {
    final colors = AppThemeColors.of(context);

    final grouped = <String, List<TrackItem>>{};
    for (final track in _library) {
      final raw = track.artist.trim();
      final artistName = raw.isEmpty ? 'Unknown Artist' : raw;
      grouped.putIfAbsent(artistName, () => []).add(track);
    }

    final artists = grouped.keys.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

    final activeArtist =
        _selectedArtist != null && grouped.containsKey(_selectedArtist)
            ? _selectedArtist
            : null;
    final artistTracks =
        activeArtist != null ? grouped[activeArtist]! : const <TrackItem>[];
    final headerColor = _colorForKey(activeArtist ?? 'Artists');
    final gradientTop = colors.isDark
        ? headerColor.withValues(alpha: 0.75)
        : Color.lerp(headerColor, colors.accent, 0.45)!.withValues(alpha: 0.22);

    return Material(
      color: colors.panelBackground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.panelBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              gradientTop,
              colors.panelBackground,
              colors.panelBackground,
            ],
            stops: const [0.0, 0.35, 1.0],
          ),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Row(
                children: [
                  if (activeArtist != null) ...[
                    IconButton(
                      tooltip: 'All Artists',
                      icon: Icon(Icons.arrow_back, color: colors.textPrimary),
                      onPressed: () => setState(() => _selectedArtist = null),
                    ),
                    const SizedBox(width: 4),
                  ] else
                    Container(
                      width: 54,
                      height: 54,
                      decoration: BoxDecoration(
                        color: colors.isDark ? headerColor : colors.accent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(
                        Icons.person,
                        color: Colors.white,
                        size: 30,
                      ),
                    ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          activeArtist == null ? 'BROWSE' : 'ARTIST',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.2,
                            color: colors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          activeArtist ?? 'Artists',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: colors.textPrimary,
                          ),
                        ),
                        Text(
                          activeArtist == null
                              ? '${artists.length} artists'
                              : '${artistTracks.length} songs',
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (activeArtist != null && artistTracks.isNotEmpty)
                    FloatingActionButton.small(
                      heroTag: 'play_artist_fab',
                      backgroundColor: colors.accent,
                      foregroundColor: colors.accentForeground,
                      tooltip: 'Play Artist',
                      onPressed: () => _playTrack(
                        artistTracks.first,
                        queueSource: artistTracks,
                      ),
                      child: const Icon(Icons.play_arrow, size: 26),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: colors.divider),
            Expanded(
              child: activeArtist == null
                  ? (artists.isEmpty
                      ? Center(
                          child: Text(
                            'No artists yet. Add songs in Library.',
                            style: TextStyle(color: colors.textMuted),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          itemCount: artists.length,
                          itemBuilder: (context, index) {
                            final artist = artists[index];
                            final tracks = grouped[artist]!;
                            Uint8List? thumb;
                            for (final t in tracks) {
                              _ensureTrackArtwork(t.path);
                              if (_artworkCache[t.path] != null) {
                                thumb = _artworkCache[t.path];
                                break;
                              }
                            }

                            return ListTile(
                              leading: Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: colors.elevatedSurface,
                                  borderRadius: BorderRadius.circular(21),
                                  border: Border.all(color: colors.panelBorder),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: thumb != null
                                    ? Image.memory(
                                        thumb,
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                        errorBuilder: (_, __, ___) => Icon(
                                          Icons.person,
                                          color: colors.textSecondary,
                                        ),
                                      )
                                    : Icon(
                                        Icons.person,
                                        color: colors.textSecondary,
                                      ),
                              ),
                              title: Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: colors.textPrimary,
                                ),
                              ),
                              subtitle: Text(
                                '${tracks.length} songs',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.textMuted,
                                ),
                              ),
                              trailing: Icon(
                                Icons.chevron_right,
                                color: colors.textMuted,
                              ),
                              onTap: () =>
                                  setState(() => _selectedArtist = artist),
                            );
                          },
                        ))
                  : _buildTrackListView(
                      colors: colors,
                      tracks: artistTracks,
                      allViewTracks: artistTracks,
                      canReorder: false,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobilePlayerBar(AppThemeColors colors, {bool isCompact = false}) {
    final maxMs = _duration.inMilliseconds.toDouble().clamp(1.0, double.infinity);
    final displayMs = (_draggingSliderMs ?? _position.inMilliseconds.toDouble())
        .clamp(0.0, maxMs);

    final trackInfo = Expanded(
      flex: isCompact ? 3 : 1,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() {
          _mobileTabIndex = 1;
          _expandLyrics = false;
        }),
        child: Row(
          children: [
            Container(
              width: isCompact ? 34 : 44,
              height: isCompact ? 34 : 44,
              decoration: BoxDecoration(
                color: colors.isDark ? _backdropColor : colors.accent,
                borderRadius: BorderRadius.circular(6),
              ),
              clipBehavior: Clip.antiAlias,
              child: _currentArtworkBytes != null
                  ? Image.memory(
                      _currentArtworkBytes!,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.album,
                        color: Colors.white,
                        size: isCompact ? 18 : 24,
                      ),
                    )
                  : Icon(
                      Icons.album,
                      color: Colors.white,
                      size: isCompact ? 18 : 24,
                    ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _currentTrack?.title ?? 'No track selected',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: isCompact ? 12 : 13,
                      color: colors.textPrimary,
                    ),
                  ),
                  Text(
                    _currentTrack?.artist ?? 'Tap Library to add songs',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: isCompact ? 10 : 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    final scrubber = SizedBox(
      height: 20,
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 2.5,
          overlayShape: SliderComponentShape.noOverlay,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
          activeTrackColor: colors.scrubberActive,
          inactiveTrackColor: colors.scrubberInactive,
          thumbColor: colors.scrubberActive,
        ),
        child: Slider(
          value: displayMs,
          max: maxMs,
          onChangeStart: (val) => setState(() => _draggingSliderMs = val),
          onChanged: (val) => setState(() => _draggingSliderMs = val),
          onChangeEnd: (val) {
            setState(() => _draggingSliderMs = null);
            _player.seek(Duration(milliseconds: val.toInt()));
          },
        ),
      ),
    );

    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Previous',
          visualDensity: VisualDensity.compact,
          icon: Icon(
            Icons.skip_previous,
            color: colors.textPrimary,
            size: isCompact ? 20 : 24,
          ),
          onPressed: _playPrevious,
        ),
        IconButton(
          iconSize: isCompact ? 28 : 34,
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.compact,
          icon: Icon(
            _isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
            color: colors.textPrimary,
          ),
          onPressed: () => _player.playOrPause(),
        ),
        IconButton(
          tooltip: 'Next',
          visualDensity: VisualDensity.compact,
          icon: Icon(
            Icons.skip_next,
            color: colors.textPrimary,
            size: isCompact ? 20 : 24,
          ),
          onPressed: () => _playNext(),
        ),
      ],
    );

    return Container(
      padding: isCompact
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 4)
          : const EdgeInsets.fromLTRB(12, 8, 12, 4),
      decoration: BoxDecoration(
        color: colors.bottomBarBackground,
        border: Border(top: BorderSide(color: colors.panelBorder)),
      ),
      child: isCompact
          ? Row(
              children: [
                trackInfo,
                const SizedBox(width: 8),
                Expanded(flex: 3, child: scrubber),
                const SizedBox(width: 4),
                controls,
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragEnd: _handleBottomBarSwipe,
                  child: Row(
                    children: [
                      trackInfo,
                      controls,
                    ],
                  ),
                ),
                scrubber,
              ],
            ),
    );
  }

  Widget _buildSidebar({bool expandWidth = false}) {
    final colors = AppThemeColors.of(context);
    final isDark = colors.isDark;

    return SizedBox(
      width: expandWidth ? double.infinity : 276,
      child: Material(
        color: colors.panelBackground,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.panelBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.asset(
                      isDark
                          ? 'assets/dark_icon.png'
                          : 'assets/light_icon..png',
                      width: 26,
                      height: 26,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.library_music,
                        color: colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Your Library',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: isDark
                        ? 'Switch to Azure Light Mode'
                        : 'Switch to AMOLED Dark Mode',
                    icon: Icon(
                      isDark
                          ? Icons.light_mode_outlined
                          : Icons.dark_mode_outlined,
                      color: colors.textSecondary,
                      size: 20,
                    ),
                    onPressed: _toggleThemeAndPersist,
                  ),
                  IconButton(
                    tooltip: 'Create Playlist',
                    icon: Icon(Icons.add, color: colors.textPrimary),
                    onPressed: _createPlaylistDialog,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ActionChip(
                    avatar: Icon(Icons.audio_file, size: 16, color: colors.accent),
                    label: Text(
                      'Add Files',
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                    ),
                    backgroundColor: colors.elevatedSurface,
                    side: BorderSide(color: colors.panelBorder),
                    onPressed: () =>
                        _pickAudioFiles(targetPlaylistId: _selectedPlaylistId),
                  ),
                  ActionChip(
                    avatar: Icon(Icons.folder_open, size: 16, color: colors.accent),
                    label: Text(
                      'Add Folders',
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                    ),
                    backgroundColor: colors.elevatedSurface,
                    side: BorderSide(color: colors.panelBorder),
                    onPressed: () => _openManageFoldersDialog(
                      targetPlaylistId: _selectedPlaylistId,
                    ),
                  ),
                  ActionChip(
                    avatar: Icon(Icons.playlist_add_check, size: 16, color: colors.accent),
                    label: Text(
                      'Load Playlist',
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                    ),
                    backgroundColor: colors.elevatedSurface,
                    side: BorderSide(color: colors.panelBorder),
                    onPressed: _loadPlaylistFromFile,
                  ),
                  ActionChip(
                    avatar: Icon(Icons.refresh, size: 16, color: colors.accent),
                    label: Text(
                      'Refresh Folders',
                      style: TextStyle(fontSize: 12, color: colors.textPrimary),
                    ),
                    backgroundColor: colors.elevatedSurface,
                    side: BorderSide(color: colors.panelBorder),
                    onPressed:
                        _isRefreshingFolders ? null : _refreshWatchedFolders,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Divider(height: 1, color: colors.divider),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  _buildSidebarNavTile(
                    title: 'All Songs',
                    subtitle: '${_library.length} tracks',
                    icon: Icons.queue_music,
                    selected: _desktopView == 'songs' &&
                        _selectedPlaylistId == null &&
                        _selectedFolderPath == null,
                    onTap: () => setState(() {
                      _selectedPlaylistId = null;
                      _selectedFolderPath = null;
                      _desktopView = 'songs';
                      _expandLyrics = false;
                      if (expandWidth) _mobileTabIndex = 0;
                    }),
                  ),
                  if (_watchedFolders.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                      child: Text(
                        'FOLDERS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.1,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                    ..._watchedFolders.map((folderPath) {
                      final selected = _desktopView == 'songs' &&
                          _selectedPlaylistId == null &&
                          _selectedFolderPath == folderPath;
                      final count = _tracksInFolder(folderPath).length;
                      return _buildSidebarNavTile(
                        title: p.basename(folderPath),
                        subtitle: '$count songs',
                        icon: Icons.folder_outlined,
                        selected: selected,
                        onTap: () => setState(() {
                          _selectedPlaylistId = null;
                          _selectedFolderPath = folderPath;
                          _desktopView = 'songs';
                          _expandLyrics = false;
                          if (expandWidth) _mobileTabIndex = 0;
                        }),
                      );
                    }),
                  ],
                  if (!expandWidth) ...[
                    _buildSidebarNavTile(
                      title: 'Artists',
                      subtitle: 'Browse by artist',
                      icon: Icons.person_outline,
                      selected: _desktopView == 'artists',
                      onTap: () => setState(() {
                        _desktopView = 'artists';
                        _expandLyrics = false;
                      }),
                    ),
                    _buildSidebarNavTile(
                      title: 'Search',
                      subtitle: 'Songs, playlists, artists',
                      icon: Icons.search,
                      selected: _desktopView == 'search',
                      onTap: () => setState(() {
                        _desktopView = 'search';
                        _expandLyrics = false;
                      }),
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                    child: Text(
                      'PLAYLISTS',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.1,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                  if (_playlists.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Text(
                        'Tap + above to create your first playlist.',
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.textMuted,
                        ),
                      ),
                    )
                  else
                    ..._playlists.map((playlist) {
                      final selected = _desktopView == 'songs' &&
                          _selectedPlaylistId == playlist.id;
                      return _buildSidebarNavTile(
                        title: playlist.name,
                        subtitle: '${playlist.trackPaths.length} songs',
                        icon: Icons.playlist_play,
                        selected: selected,
                        onTap: () => setState(() {
                          _selectedPlaylistId = playlist.id;
                          _selectedFolderPath = null;
                          _desktopView = 'songs';
                          _expandLyrics = false;
                          if (expandWidth) _mobileTabIndex = 0;
                        }),
                        trailing: PopupMenuButton<String>(
                          icon: Icon(
                            Icons.more_horiz,
                            size: 18,
                            color: colors.textMuted,
                          ),
                          onSelected: (action) {
                            if (action == 'rename') {
                              _renamePlaylistDialog(playlist);
                            } else if (action == 'save') {
                              _savePlaylistToFile(playlist);
                            } else if (action == 'delete') {
                              _deletePlaylist(playlist);
                            }
                          },
                          itemBuilder: (context) => const [
                            PopupMenuItem(value: 'rename', child: Text('Rename')),
                            PopupMenuItem(
                              value: 'save',
                              child: Text('Save Playlist'),
                            ),
                            PopupMenuItem(value: 'delete', child: Text('Delete')),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebarNavTile({
    required String title,
    required String subtitle,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    final colors = AppThemeColors.of(context);
    return ListTile(
      dense: true,
      selected: selected,
      selectedTileColor: colors.tileSelectedBackground,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: selected ? colors.accent : colors.elevatedSurface,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(
          icon,
          color: selected ? colors.accentForeground : colors.textSecondary,
          size: 20,
        ),
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: selected ? colors.accent : colors.textPrimary,
        ),
      ),
      subtitle: Text(
        subtitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11, color: colors.textMuted),
      ),
      trailing: trailing,
      onTap: onTap,
    );
  }

  Widget _buildMainPlaylistView() {
    final colors = AppThemeColors.of(context);
    final isCompact = MediaQuery.sizeOf(context).height < 520;
    final playlist = _selectedPlaylist;
    final activeFolder = playlist == null ? _selectedFolderPath : null;
    final viewTitle = playlist?.name ??
        (activeFolder != null ? p.basename(activeFolder) : 'All Songs');
    final tracks = _filteredTracks;
    final allViewTracks = _tracksInSelectedView;
    final headerColor = _colorForKey(viewTitle);
    final gradientTop = colors.isDark
        ? headerColor.withValues(alpha: 0.75)
        : Color.lerp(headerColor, colors.accent, 0.45)!.withValues(alpha: 0.22);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: _watchedFolders.isEmpty
          ? null
          : (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (velocity.abs() < 150) return;
              _rotateFolderView(velocity < 0 ? 1 : -1);
            },
      child: Material(
      color: colors.panelBackground,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.panelBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              gradientTop,
              colors.panelBackground,
              colors.panelBackground,
            ],
            stops: const [0.0, 0.35, 1.0],
          ),
        ),
        child: Column(
          children: [
            Padding(
              padding: isCompact
                  ? const EdgeInsets.fromLTRB(14, 8, 14, 8)
                  : const EdgeInsets.fromLTRB(18, 16, 18, 12),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isNarrow = constraints.maxWidth < 460;
                  final iconSize = isCompact ? 42.0 : (isNarrow ? 52.0 : 72.0);
                  final actionButtons = <Widget>[
                    IconButton(
                      tooltip: 'Refresh Folders',
                      visualDensity: isNarrow
                          ? VisualDensity.compact
                          : VisualDensity.standard,
                      icon: _isRefreshingFolders
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colors.accent,
                              ),
                            )
                          : Icon(Icons.refresh, color: colors.textSecondary),
                      onPressed:
                          _isRefreshingFolders ? null : _refreshWatchedFolders,
                    ),
                    if (playlist != null)
                      IconButton(
                        tooltip: 'Save Playlist',
                        visualDensity: isNarrow
                            ? VisualDensity.compact
                            : VisualDensity.standard,
                        icon: Icon(Icons.save_alt, color: colors.textSecondary),
                        onPressed: () => _savePlaylistToFile(playlist),
                      ),
                    if (allViewTracks.isNotEmpty)
                      IconButton(
                        tooltip: playlist == null
                            ? 'Delete All Songs'
                            : 'Clear Playlist',
                        visualDensity: isNarrow
                            ? VisualDensity.compact
                            : VisualDensity.standard,
                        icon: Icon(
                          Icons.delete_sweep_outlined,
                          color: colors.textSecondary,
                        ),
                        onPressed: _confirmAndClearCurrentView,
                      ),
                  ];

                  final playFab = allViewTracks.isNotEmpty
                      ? FloatingActionButton.small(
                          heroTag: 'play_all_fab',
                          backgroundColor: colors.accent,
                          foregroundColor: colors.accentForeground,
                          tooltip: 'Play Playlist',
                          onPressed: () => _playTrack(
                            allViewTracks.first,
                            queueSource: allViewTracks,
                          ),
                          child: const Icon(Icons.play_arrow, size: 26),
                        )
                      : null;

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: iconSize,
                            height: iconSize,
                            decoration: BoxDecoration(
                              color:
                                  colors.isDark ? headerColor : colors.accent,
                              borderRadius: BorderRadius.circular(8),
                              boxShadow: [
                                BoxShadow(
                                  color: colors.isDark
                                      ? Colors.black45
                                      : colors.accent.withValues(alpha: 0.28),
                                  blurRadius: 12,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: Icon(
                              playlist != null
                                  ? Icons.queue_music
                                  : (activeFolder != null
                                      ? Icons.folder
                                      : Icons.library_music),
                              color: Colors.white,
                              size: isCompact ? 22 : (isNarrow ? 26 : 36),
                            ),
                          ),
                          SizedBox(width: isCompact || isNarrow ? 12 : 18),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (!isCompact)
                                  Text(
                                    playlist != null
                                        ? 'PLAYLIST'
                                        : (activeFolder != null
                                            ? 'FOLDER • SWIPE TO SWITCH'
                                            : (_watchedFolders.isNotEmpty
                                                ? 'MASTER PLAYLIST • SWIPE TO SWITCH'
                                                : 'LIBRARY')),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1.2,
                                      color: colors.textSecondary,
                                    ),
                                  ),
                                if (!isCompact) const SizedBox(height: 2),
                                Text(
                                  viewTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize:
                                        isCompact ? 18 : (isNarrow ? 22 : 28),
                                    fontWeight: FontWeight.w800,
                                    color: colors.textPrimary,
                                  ),
                                ),
                                SizedBox(height: isCompact ? 1 : 2),
                                Text(
                                  '${allViewTracks.length} songs',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isCompact ? 11 : 13,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (!isNarrow) ...[
                            ...actionButtons,
                            if (playFab != null) ...[
                              const SizedBox(width: 4),
                              playFab,
                            ],
                          ] else if (playFab != null) ...[
                            const SizedBox(width: 8),
                            playFab,
                          ],
                        ],
                      ),
                      if (isNarrow && actionButtons.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: actionButtons,
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      onChanged: (val) => setState(() => _searchQuery = val),
                      decoration: InputDecoration(
                        hintText: 'Search title or artist...',
                        prefixIcon: const Icon(Icons.search, size: 18),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                        isDense: true,
                        filled: true,
                        fillColor: colors.inputFill,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: () =>
                        _pickAudioFiles(targetPlaylistId: _selectedPlaylistId),
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(playlist == null ? 'Add Music' : 'Add to Playlist'),
                  ),
                ],
              ),
            ),
            if (playlist == null && _watchedFolders.isNotEmpty)
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: const Text('All Songs'),
                        selected: _selectedFolderPath == null,
                        onSelected: (_) =>
                            setState(() => _selectedFolderPath = null),
                      ),
                    ),
                    ..._watchedFolders.map(
                      (folder) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(p.basename(folder)),
                          selected: _selectedFolderPath == folder,
                          onSelected: (_) =>
                              setState(() => _selectedFolderPath = folder),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Divider(height: 1, color: colors.divider),
            Expanded(
              child: tracks.isEmpty
                  ? _buildEmptyPlaylistState(playlist != null)
                  : _buildTrackListView(
                      colors: colors,
                      tracks: tracks,
                      allViewTracks: allViewTracks,
                      canReorder: _searchQuery.trim().isEmpty,
                    ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildTrackListView({
    required AppThemeColors colors,
    required List<TrackItem> tracks,
    required List<TrackItem> allViewTracks,
    required bool canReorder,
  }) {
    Widget buildRow(int index) {
      final track = tracks[index];
      final isSelected = track == _currentTrack;
      _ensureTrackArtwork(track.path);
      final artBytes = _artworkCache[track.path];

      Widget buildSwipeBackground(Alignment alignment) {
        return Container(
          color: Colors.redAccent.withValues(alpha: 0.85),
          alignment: alignment,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline, color: Colors.white),
              SizedBox(width: 6),
              Text(
                'Remove',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      }

      return Dismissible(
        key: ValueKey(track.path),
        direction: DismissDirection.horizontal,
        background: buildSwipeBackground(Alignment.centerLeft),
        secondaryBackground: buildSwipeBackground(Alignment.centerRight),
        onDismissed: (_) => _removeTrackFromCurrentView(track),
        child: ListTile(
          selected: isSelected,
          selectedTileColor: colors.tileSelectedBackground,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 26,
              child: Center(
                child: isSelected
                    ? Icon(
                        _isPlaying
                            ? Icons.equalizer
                            : Icons.pause_circle_outline,
                        color: colors.accent,
                        size: 20,
                      )
                    : Text(
                        '${index + 1}',
                        style: TextStyle(color: colors.textMuted, fontSize: 13),
                      ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: colors.elevatedSurface,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: colors.panelBorder),
              ),
              clipBehavior: Clip.antiAlias,
              child: artBytes != null
                  ? Image.memory(
                      artBytes,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.music_note,
                        color: isSelected ? colors.accent : colors.textSecondary,
                        size: 20,
                      ),
                    )
                  : Icon(
                      Icons.music_note,
                      color: isSelected ? colors.accent : colors.textSecondary,
                      size: 20,
                    ),
            ),
          ],
        ),
        title: Text(
          track.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            color: isSelected ? colors.accent : colors.textPrimary,
          ),
        ),
        subtitle: Text(
          track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            color: colors.textMuted,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canReorder)
              ReorderableDragStartListener(
                index: index,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(
                    Icons.drag_indicator,
                    size: 18,
                    color: colors.textMuted,
                  ),
                ),
              ),
            _buildTrackMenu(track),
          ],
        ),
          onTap: () => _playTrack(
            track,
            queueSource: allViewTracks,
          ),
        ),
      );
    }

    if (!canReorder) {
      return ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: tracks.length,
        itemBuilder: (context, index) => buildRow(index),
      );
    }

    return ReorderableListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      buildDefaultDragHandles: false,
      itemCount: tracks.length,
      onReorder: _reorderTracks,
      proxyDecorator: (child, index, animation) {
        return Material(
          elevation: 6,
          color: colors.elevatedSurface,
          borderRadius: BorderRadius.circular(8),
          child: child,
        );
      },
      itemBuilder: (context, index) => buildRow(index),
    );
  }

  Widget _buildTrackMenu(TrackItem track) {
    final colors = AppThemeColors.of(context);
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_vert, size: 18, color: colors.textMuted),
      onSelected: (value) {
        if (value == 'remove') {
          _removeTrackFromCurrentView(track);
        } else if (value.startsWith('playlist:')) {
          final playlistId = value.substring('playlist:'.length);
          _addTrackToPlaylist(track, playlistId);
        }
      },
      itemBuilder: (context) {
        return [
          if (_playlists.isNotEmpty)
            PopupMenuItem<String>(
              enabled: false,
              child: Text(
                'Add to Playlist',
                style: TextStyle(fontSize: 12, color: colors.textMuted),
              ),
            ),
          ..._playlists.map(
            (pl) => PopupMenuItem<String>(
              value: 'playlist:${pl.id}',
              child: Row(
                children: [
                  const Icon(Icons.playlist_add, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(pl.name, overflow: TextOverflow.ellipsis),
                  ),
                ],
              ),
            ),
          ),
          if (_playlists.isNotEmpty) const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'remove',
            child: Text(
              _selectedPlaylistId == null
                  ? 'Remove from Library'
                  : 'Remove from Playlist',
            ),
          ),
        ];
      },
    );
  }

  Widget _buildEmptyPlaylistState(bool isPlaylistView) {
    final colors = AppThemeColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.music_note_outlined, size: 48, color: colors.textMuted),
            const SizedBox(height: 12),
            Text(
              _searchQuery.isNotEmpty
                  ? 'No songs match "$_searchQuery"'
                  : isPlaylistView
                      ? 'This playlist has no songs yet'
                      : 'Your library is empty',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Add MP3, FLAC, WAV, or M4A files—or import a whole music folder.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.textMuted),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              children: [
                FilledButton.icon(
                  onPressed: () =>
                      _pickAudioFiles(targetPlaylistId: _selectedPlaylistId),
                  icon: const Icon(Icons.audio_file, size: 18),
                  label: const Text('Add Music Files'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _openManageFoldersDialog(
                    targetPlaylistId: _selectedPlaylistId,
                  ),
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: const Text('Import Folders'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLyricsStageWidget() {
    final isMobile = MediaQuery.sizeOf(context).width < 900;
    return LyricsStage(
      key: _lyricsStageKey,
      currentTrack: _currentTrack,
      lyricsData: _lyricsData,
      activeLyricIndex: _activeLyricIndex,
      isLoading: _isLoadingLyrics,
      statusMessage: _lyricsStatus,
      backdropColor: _backdropColor,
      isExpanded: _expandLyrics,
      isVisible: isMobile ? _mobileTabIndex == 1 : (_showLyricsPanel || _expandLyrics),
      onSeekToLine: (timestamp) => _player.seek(timestamp),
      onLoadLrcFile: _loadLrcFileForCurrentTrack,
      onEditLyrics: _openEditLyricsDialog,
      onRetryOnline: () {
        if (_currentTrack != null) {
          _loadLyricsForTrack(_currentTrack!, allowOnlineFallback: true);
        }
      },
      onToggleExpand: () => setState(() {
        _expandLyrics = !_expandLyrics;
        if (_expandLyrics) _showLyricsPanel = true;
      }),
    );
  }

  Widget _buildBottomPlayerBar() {
    final colors = AppThemeColors.of(context);
    final maxMs = _duration.inMilliseconds.toDouble().clamp(1.0, double.infinity);
    final displayMs = (_draggingSliderMs ?? _position.inMilliseconds.toDouble())
        .clamp(0.0, maxMs);

    return Container(
      height: 98,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: colors.bottomBarBackground,
        border: Border(top: BorderSide(color: colors.panelBorder)),
      ),
      child: Row(
        children: [
          // Left: Current Track Info
          Expanded(
            flex: 3,
            child: Row(
              children: [
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: colors.isDark ? _backdropColor : colors.accent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: _currentArtworkBytes != null
                      ? Image.memory(
                          _currentArtworkBytes!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          errorBuilder: (_, __, ___) => const Icon(
                            Icons.album,
                            color: Colors.white,
                            size: 28,
                          ),
                        )
                      : const Icon(Icons.album, color: Colors.white, size: 28),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _currentTrack?.title ?? 'No track selected',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _currentTrack?.artist ?? 'Add songs or create a playlist',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Center: Playback Controls & Scrubber
          Expanded(
            flex: 4,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: 'Shuffle',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.shuffle,
                        size: 20,
                        color: _shuffleEnabled
                            ? colors.accent
                            : colors.textMuted,
                      ),
                      onPressed: () =>
                          setState(() => _shuffleEnabled = !_shuffleEnabled),
                    ),
                    IconButton(
                      tooltip: 'Previous',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.skip_previous, color: colors.textPrimary),
                      onPressed: _playPrevious,
                    ),
                    IconButton(
                      tooltip: 'Back 10s',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.replay_10, color: colors.textSecondary, size: 20),
                      onPressed: () => _seekRelative(const Duration(seconds: -10)),
                    ),
                    IconButton(
                      iconSize: 38,
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        _isPlaying
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_filled,
                        color: colors.textPrimary,
                      ),
                      onPressed: () => _player.playOrPause(),
                    ),
                    IconButton(
                      tooltip: 'Forward 10s',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.forward_10, color: colors.textSecondary, size: 20),
                      onPressed: () => _seekRelative(const Duration(seconds: 10)),
                    ),
                    IconButton(
                      tooltip: 'Next',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.skip_next, color: colors.textPrimary),
                      onPressed: () => _playNext(),
                    ),
                    IconButton(
                      tooltip: switch (_repeatMode) {
                        PlaybackRepeatMode.off => 'Repeat: Off',
                        PlaybackRepeatMode.all => 'Repeat: All',
                        PlaybackRepeatMode.one => 'Repeat: One',
                      },
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        _repeatMode == PlaybackRepeatMode.one
                            ? Icons.repeat_one
                            : Icons.repeat,
                        size: 20,
                        color: _repeatMode == PlaybackRepeatMode.off
                            ? colors.textMuted
                            : colors.accent,
                      ),
                      onPressed: _cycleRepeatMode,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    Text(
                      _formatDuration(Duration(milliseconds: displayMs.toInt())),
                      style: TextStyle(fontSize: 11, color: colors.textSecondary),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: SizedBox(
                        height: 24,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            overlayShape: SliderComponentShape.noOverlay,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 5,
                            ),
                            activeTrackColor: colors.scrubberActive,
                            inactiveTrackColor: colors.scrubberInactive,
                            thumbColor: colors.scrubberActive,
                          ),
                          child: Slider(
                            value: displayMs,
                            max: maxMs,
                            onChangeStart: (val) =>
                                setState(() => _draggingSliderMs = val),
                            onChanged: (val) =>
                                setState(() => _draggingSliderMs = val),
                            onChangeEnd: (val) {
                              setState(() => _draggingSliderMs = null);
                              _player.seek(Duration(milliseconds: val.toInt()));
                            },
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatDuration(_duration),
                      style: TextStyle(fontSize: 11, color: colors.textSecondary),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // Right: Lyrics Toggle & Volume Control
          Expanded(
            flex: 3,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: _showLyricsPanel ? 'Hide Lyrics' : 'Show Lyrics',
                  icon: Icon(
                    Icons.mic_external_on,
                    size: 20,
                    color: _showLyricsPanel
                        ? colors.accent
                        : colors.textSecondary,
                  ),
                  onPressed: () => setState(() {
                    if (_expandLyrics) {
                      _expandLyrics = false;
                      _showLyricsPanel = false;
                    } else {
                      _showLyricsPanel = !_showLyricsPanel;
                    }
                  }),
                ),
                const SizedBox(width: 4),
                Listener(
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent) {
                      final delta = event.scrollDelta.dy < 0 ? 5.0 : -5.0;
                      final next = (_volume + delta).clamp(0.0, 100.0);
                      setState(() {
                        _volume = next;
                        if (_volume > 0) _lastNonZeroVolume = _volume;
                      });
                      _player.setVolume(next);
                    }
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip:
                            '${_volume == 0 ? 'Unmute' : 'Mute'} (${_volume.round()}%)',
                        icon: Icon(
                          _volume == 0
                              ? Icons.volume_off
                              : _volume < 45
                                  ? Icons.volume_down
                                  : Icons.volume_up,
                          size: 20,
                          color: colors.textSecondary,
                        ),
                        onPressed: () {
                          setState(() {
                            if (_volume > 0) {
                              _lastNonZeroVolume = _volume;
                              _volume = 0;
                            } else {
                              _volume = _lastNonZeroVolume;
                            }
                          });
                          _player.setVolume(_volume);
                        },
                      ),
                      SizedBox(
                        width: 105,
                        child: Slider(
                          value: _volume,
                          min: 0,
                          max: 100,
                          activeColor: colors.accent,
                          onChanged: (val) {
                            setState(() {
                              _volume = val;
                              if (_volume > 0) _lastNonZeroVolume = _volume;
                            });
                            _player.setVolume(val);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TextPromptDialog extends StatefulWidget {
  final String title;
  final String initialValue;
  final String? hintText;
  final String confirmLabel;
  final int maxLines;
  final double? dialogWidth;

  const _TextPromptDialog({
    required this.title,
    required this.confirmLabel,
    this.initialValue = '',
    this.hintText,
    this.maxLines = 1,
    this.dialogWidth,
  });

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: _controller,
      autofocus: true,
      maxLines: widget.maxLines,
      decoration: InputDecoration(
        hintText: widget.hintText,
        border: const OutlineInputBorder(),
      ),
      onSubmitted: widget.maxLines == 1
          ? (val) => Navigator.of(context).pop(val)
          : null,
    );

    return AlertDialog(
      backgroundColor: AppThemeColors.of(context).dialogBackground,
      title: Text(widget.title),
      content: widget.dialogWidth != null
          ? SizedBox(width: widget.dialogWidth, child: field)
          : field,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
