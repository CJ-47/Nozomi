import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:nozomi/main.dart';
import 'package:nozomi/models/player_models.dart';
import 'package:nozomi/services/artwork_service.dart';
import 'package:nozomi/services/audio_player_adapter.dart';
import 'package:nozomi/services/library_storage.dart';
import 'package:nozomi/services/lrc_parser.dart';
import 'package:nozomi/services/lyrics_service.dart';
import 'package:nozomi/services/playlist_io.dart';
import 'package:nozomi/theme/app_theme.dart';

class FakeAudioPlayerAdapter implements AudioPlayerAdapter {
  final _playingController = StreamController<bool>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration>.broadcast();
  final _completedController = StreamController<bool>.broadcast();

  final List<String> openedPaths = [];
  final List<Duration> seeks = [];
  double volume = 80;
  bool isPlaying = false;

  @override
  Stream<bool> get playingStream => _playingController.stream;

  @override
  Stream<Duration> get positionStream => _positionController.stream;

  @override
  Stream<Duration> get durationStream => _durationController.stream;

  @override
  Stream<bool> get completedStream => _completedController.stream;

  @override
  Future<void> open(String path) async {
    openedPaths.add(path);
    isPlaying = true;
    _playingController.add(true);
    _durationController.add(const Duration(minutes: 3));
    _positionController.add(Duration.zero);
  }

  @override
  Future<void> play() async {
    if (!isPlaying) {
      isPlaying = true;
      _playingController.add(true);
    }
  }

  @override
  Future<void> playOrPause() async {
    isPlaying = !isPlaying;
    _playingController.add(isPlaying);
  }

  @override
  Future<void> pause() async {
    if (isPlaying) {
      isPlaying = false;
      _playingController.add(false);
    }
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    _positionController.add(position);
  }

  @override
  Future<void> setVolume(double vol) async {
    volume = vol;
  }

  void emitPosition(Duration position) {
    _positionController.add(position);
  }

  void emitCompleted() {
    _completedController.add(true);
  }

  @override
  Future<void> dispose() async {
    await _playingController.close();
    await _positionController.close();
    await _durationController.close();
    await _completedController.close();
  }
}

class InMemoryLibraryStorage extends LibraryStorage {
  LibraryState state;
  final Map<String, Map<String, dynamic>> cachedLyrics = {};

  InMemoryLibraryStorage({
    this.state = const LibraryState(tracks: [], playlists: []),
  }) : super(baseDirectory: Directory.systemTemp);

  @override
  Future<LibraryState> loadLibrary() async => state;

  @override
  Future<void> saveLibrary(
    List<TrackItem> tracks,
    List<UserPlaylist> playlists, {
    List<String> watchedFolders = const [],
    String? themeMode,
  }) async {
    state = LibraryState(
      tracks: tracks,
      playlists: playlists,
      watchedFolders: watchedFolders,
      themeMode: themeMode ?? state.themeMode,
    );
  }

  @override
  Future<Map<String, dynamic>?> readCachedLyrics(String trackPath) async =>
      cachedLyrics[trackPath];

  @override
  Future<void> writeCachedLyrics({
    required String trackPath,
    required String rawText,
    required bool isSynced,
    required String sourceLabel,
  }) async {
    cachedLyrics[trackPath] = {
      'rawText': rawText,
      'isSynced': isSynced,
      'sourceLabel': sourceLabel,
    };
  }

  @override
  Future<void> deleteCachedLyrics(String trackPath) async {
    cachedLyrics.remove(trackPath);
  }
}

void main() {
  group('LrcParser', () {
    test('parses multi-timestamp LRC lines, offset, and sorts chronologically',
        () {
      const raw = '''
[ar:Test Artist]
[ti:Test Song]
[offset:500]
[00:10.00][00:30.00]Chorus line
[00:05.25]First verse
''';

      final lines = LrcParser.parseSynced(raw);
      expect(lines.length, 3);
      expect(lines[0].text, 'First verse');
      expect(lines[0].timestamp, const Duration(milliseconds: 5750));
      expect(lines[1].text, 'Chorus line');
      expect(lines[1].timestamp, const Duration(milliseconds: 10500));
      expect(lines[2].text, 'Chorus line');
      expect(lines[2].timestamp, const Duration(milliseconds: 30500));
    });

    test('falls back to plain lyrics when no timestamps exist', () {
      const raw = 'Line one\n\nLine two\n';
      final data = LrcParser.parseAuto(raw, sourceLabel: 'Custom');
      expect(data.isSynced, isFalse);
      expect(data.lines.map((e) => e.text).toList(), ['Line one', 'Line two']);
    });
  });

  group('LibraryStorage & LyricsService', () {
    late Directory tempDir;
    late LibraryStorage storage;
    late LyricsService lyricsService;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('lyricflow_test_');
      storage = LibraryStorage(baseDirectory: tempDir);
      lyricsService = LyricsService(storage: storage);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists tracks and playlists locally', () async {
      const tracks = [
        TrackItem(path: r'C:\Music\A - B.mp3', title: 'B', artist: 'A'),
      ];
      const playlists = [
        UserPlaylist(
          id: 'pl1',
          name: 'Favorites',
          trackPaths: [r'C:\Music\A - B.mp3'],
        ),
      ];

      await storage.saveLibrary(tracks, playlists, themeMode: 'light');
      final loaded = await storage.loadLibrary();

      expect(loaded.tracks.length, 1);
      expect(loaded.tracks.first.title, 'B');
      expect(loaded.playlists.length, 1);
      expect(loaded.playlists.first.name, 'Favorites');
      expect(loaded.playlists.first.trackPaths, [r'C:\Music\A - B.mp3']);
      expect(loaded.themeMode, 'light');
    });

    test('loads sidecar .lrc file completely offline', () async {
      final songDir = Directory(p.join(tempDir.path, 'music'));
      await songDir.create(recursive: true);
      final audioPath = p.join(songDir.path, 'Artist - Demo.mp3');
      final lrcPath = p.join(songDir.path, 'Artist - Demo.lrc');

      await File(audioPath).writeAsString('');
      await File(lrcPath).writeAsString('[00:01.00]Offline lyric line');

      final track = LyricsService.trackFromFilePath(audioPath);
      final data = await lyricsService.loadLyrics(
        track,
        allowOnlineFallback: false,
      );

      expect(data, isNotNull);
      expect(data!.isSynced, isTrue);
      expect(data.lines.single.text, 'Offline lyric line');
    });
  });

  group('PlayerShell UI', () {
    testWidgets('creates playlist and syncs lyrics while playing',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const audioPath = r'C:\Music\Aurora - Runaway.mp3';
      final storage = InMemoryLibraryStorage(
        state: LibraryState(
          tracks: [LyricsService.trackFromFilePath(audioPath)],
          playlists: const [
            UserPlaylist(
              id: 'chill',
              name: 'Chill Mix',
              trackPaths: [],
            ),
          ],
        ),
      );
      storage.cachedLyrics[audioPath] = {
        'rawText':
            '[00:01.00]I was listening to the ocean\n[00:05.00]I saw a face in the sand\n',
        'isSynced': true,
        'sourceLabel': 'Offline Cache',
      };

      final fakePlayer = FakeAudioPlayerAdapter();
      final lyricsService = LyricsService(storage: storage);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: lyricsService,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Chill Mix'), findsOneWidget);
      expect(find.text('Runaway'), findsOneWidget);

      // Create a new playlist via the + button
      await tester.tap(find.byTooltip('Create Playlist'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Road Trip');
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();

      expect(find.text('Road Trip'), findsWidgets);

      // Switch back to All Songs and play the track
      await tester.tap(find.text('All Songs'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Runaway'));
      await tester.pumpAndSettle();

      expect(fakePlayer.openedPaths, [audioPath]);
      expect(find.text('I was listening to the ocean'), findsOneWidget);
      expect(find.text('I saw a face in the sand'), findsOneWidget);

      // Advance playback position past 5 seconds to sync the second lyric line
      fakePlayer.emitPosition(const Duration(seconds: 6));
      await tester.pumpAndSettle();

      // Clicking a lyric line seeks the player to its timestamp
      await tester.tap(find.text('I was listening to the ocean'));
      await tester.pump();
      expect(fakePlayer.seeks, contains(const Duration(seconds: 1)));

      // Desktop sidebar exposes Artists and Search views
      await tester.tap(find.text('Artists'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('All Artists'), findsNothing);
      expect(find.text('Aurora'), findsWidgets);

      await tester.tap(find.text('Search'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.widgetWithText(TextField, 'Songs, playlists, or artists...'),
        findsOneWidget,
      );
    });

    testWidgets('toggles between AMOLED dark mode and Azure light mode',
        (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = InMemoryLibraryStorage();
      final fakePlayer = FakeAudioPlayerAdapter();
      final lyricsService = LyricsService(storage: storage);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: lyricsService,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Starts in AMOLED pure black dark mode
      MaterialApp app = tester.widget(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.dark);
      expect(
        app.darkTheme?.scaffoldBackgroundColor,
        AppThemeColors.dark.scaffoldBackground,
      );
      expect(AppThemeColors.dark.panelBackground, const Color(0xFF000000));

      // Toggle to Azure light mode
      await tester.tap(find.byTooltip('Switch to Azure Light Mode'));
      await tester.pump(const Duration(milliseconds: 700));

      app = tester.widget(find.byType(MaterialApp));
      expect(app.themeMode, ThemeMode.light);
      expect(
        app.theme?.scaffoldBackgroundColor,
        AppThemeColors.light.scaffoldBackground,
      );
      expect(AppThemeColors.light.accent, const Color(0xFF007FFF));
      expect(storage.state.themeMode, 'light');
    });

    testWidgets(
        'renders responsive mobile layout with Lyrics in middle and auto-switches on play/end',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = InMemoryLibraryStorage(
        state: const LibraryState(
          tracks: [
            TrackItem(
              path: r'C:\Music\Aurora - Runaway.mp3',
              title: 'Runaway',
              artist: 'Aurora',
            ),
          ],
          playlists: [],
        ),
      );
      final fakePlayer = FakeAudioPlayerAdapter();
      final lyricsService = LyricsService(storage: storage);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: lyricsService,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      NavigationBar navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.destinations.length, 5);
      expect(navBar.selectedIndex, 0); // Starts on Songs
      expect(
        (navBar.destinations[1] as NavigationDestination).label,
        'Lyrics',
      );

      // Tapping a song switches to Lyrics (index 1)
      await tester.tap(find.text('Runaway'));
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 1);

      // Ending the song/playlist defaults back to Songs (index 0)
      fakePlayer.emitCompleted();
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 0);

      // Tapping the bottom mini-player bar opens Lyrics (index 1)
      await tester.tap(find.text('Runaway').last);
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 1);

      await tester.tap(find.text('Library'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Add Files'), findsOneWidget);
      expect(find.text('Load Playlist'), findsOneWidget);

      // Swipe right on bottom NavigationBar moves Library (2) -> Artists (3)
      await tester.fling(find.byType(NavigationBar), const Offset(200, 0), 800);
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 3);
      expect(find.text('Aurora'), findsWidgets);

      // Swipe right moves Artists (3) -> Search (4)
      await tester.fling(find.byType(NavigationBar), const Offset(200, 0), 800);
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 4);

      // Swipe right wraps circularly Search (4) -> Songs (0)
      await tester.fling(find.byType(NavigationBar), const Offset(200, 0), 800);
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 0);

      // Swipe left wraps circularly Songs (0) -> Search (4)
      await tester.fling(find.byType(NavigationBar), const Offset(-200, 0), 800);
      await tester.pump(const Duration(milliseconds: 100));
      navBar = tester.widget(find.byType(NavigationBar));
      expect(navBar.selectedIndex, 4);

      // Search filters songs by title/artist
      await tester.enterText(
        find.widgetWithText(TextField, 'Songs, playlists, or artists...'),
        'Aurora',
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Runaway'), findsWidgets);
    });

    testWidgets('renders compact landscape layout with NavigationRail',
        (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = InMemoryLibraryStorage(
        state: const LibraryState(
          tracks: [
            TrackItem(
              path: r'C:\Music\Aurora - Runaway.mp3',
              title: 'Runaway',
              artist: 'Aurora',
            ),
          ],
          playlists: [],
        ),
      );
      final fakePlayer = FakeAudioPlayerAdapter();
      final lyricsService = LyricsService(storage: storage);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: lyricsService,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(NavigationRail), findsOneWidget);
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.destinations.length, 5);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.text('Runaway'), findsOneWidget);
    });

    testWidgets('Repeat One automatically replays track on completion',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const trackPath = r'C:\Music\Runaway - Aurora.mp3';
      final storage = InMemoryLibraryStorage(
        state: const LibraryState(
          tracks: [
            TrackItem(path: trackPath, title: 'Runaway', artist: 'Aurora'),
          ],
          playlists: [],
        ),
      );
      final fakePlayer = FakeAudioPlayerAdapter();
      final lyricsService = LyricsService(storage: storage);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: lyricsService,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Play track
      await tester.tap(find.text('Runaway'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(fakePlayer.openedPaths, [trackPath]);

      // Cycle Repeat: Off -> All -> One
      await tester.tap(find.byTooltip('Repeat: Off'));
      await tester.pump();
      await tester.tap(find.byTooltip('Repeat: All'));
      await tester.pump();
      expect(find.byTooltip('Repeat: One'), findsOneWidget);

      // Completing the track replays it automatically
      fakePlayer.emitCompleted();
      await tester.pump(const Duration(milliseconds: 100));
      expect(fakePlayer.openedPaths, [trackPath, trackPath]);
      expect(fakePlayer.isPlaying, isTrue);
    });

    testWidgets('supports swipe to remove track and Delete All with confirmation',
        (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final storage = InMemoryLibraryStorage(
        state: const LibraryState(
          tracks: [
            TrackItem(path: r'C:\Music\One.mp3', title: 'One', artist: 'A'),
            TrackItem(path: r'C:\Music\Two.mp3', title: 'Two', artist: 'B'),
          ],
          playlists: [],
        ),
      );
      final fakePlayer = FakeAudioPlayerAdapter();
      final lyricsService = LyricsService(storage: storage);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: lyricsService,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('One'), findsOneWidget);
      expect(find.text('Two'), findsOneWidget);

      // Swipe left to remove 'One'
      await tester.drag(find.text('One'), const Offset(-400, 0));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('One'), findsNothing);
      expect(find.text('Two'), findsOneWidget);

      // Tap Delete All icon at top and confirm
      await tester.tap(find.byTooltip('Delete All Songs'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Delete All Songs?'), findsOneWidget);

      await tester.tap(find.text('Delete All'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Two'), findsNothing);
      expect(storage.state.tracks, isEmpty);
    });
  });

  group('PlaylistIO', () {
    test('serializes and parses M3U8 playlists including relative paths', () {
      const track = TrackItem(
        path: r'C:\Music\Aurora - Runaway.flac',
        title: 'Runaway',
        artist: 'Aurora',
      );
      const playlist = UserPlaylist(
        id: 'pl1',
        name: 'FLAC Favorites',
        trackPaths: [r'C:\Music\Aurora - Runaway.flac'],
      );

      final m3u = PlaylistIO.serializeM3u(playlist, {track.path: track});
      final parsed = PlaylistIO.parsePlaylistContent(
        m3u,
        filePath: r'C:\Playlists\fav.m3u8',
      );

      expect(parsed.name, 'FLAC Favorites');
      expect(parsed.tracks.length, 1);
      expect(parsed.tracks.first.path, r'C:\Music\Aurora - Runaway.flac');
      expect(parsed.tracks.first.artist, 'Aurora');
      expect(parsed.tracks.first.title, 'Runaway');

      final relParsed = PlaylistIO.parsePlaylistContent(
        'Track One.flac\n',
        filePath: r'C:\Music\my_mix.m3u',
      );
      expect(relParsed.name, 'my_mix');
      expect(relParsed.tracks.single.path, r'C:\Music\Track One.flac');
    });

    test('serializes and parses JSON playlists', () {
      const track = TrackItem(
        path: r'C:\Music\Demo.mp3',
        title: 'Demo',
        artist: 'Artist',
      );
      const playlist = UserPlaylist(
        id: 'pl2',
        name: 'Saved Mix',
        trackPaths: [r'C:\Music\Demo.mp3'],
      );

      final jsonStr = PlaylistIO.serializeJson(playlist, {track.path: track});
      final parsed = PlaylistIO.parsePlaylistContent(
        jsonStr,
        filePath: r'C:\Playlists\Saved Mix.json',
      );

      expect(parsed.name, 'Saved Mix');
      expect(parsed.tracks.length, 1);
      expect(parsed.tracks.first.path, r'C:\Music\Demo.mp3');
      expect(parsed.tracks.first.title, 'Demo');
      expect(parsed.tracks.first.artist, 'Artist');
    });
  });

  group('ArtworkService', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('nozomi_art_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('extracts embedded FLAC PICTURE block artwork', () async {
      final pngBytes = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02,
      ]);
      final mime = 'image/png'.codeUnits;
      final blockPayload = BytesBuilder()
        ..add([0, 0, 0, 3]) // Cover (front)
        ..add([0, 0, 0, mime.length])
        ..add(mime)
        ..add([0, 0, 0, 0]) // description len
        ..add(List.filled(16, 0)) // width/height/depth/colors
        ..add([0, 0, 0, pngBytes.length])
        ..add(pngBytes);
      final blockBytes = blockPayload.toBytes();
      final flac = BytesBuilder()
        ..add('fLaC'.codeUnits)
        ..add([
          0x86, // last block + type 6 (PICTURE)
          (blockBytes.length >> 16) & 0xFF,
          (blockBytes.length >> 8) & 0xFF,
          blockBytes.length & 0xFF,
        ])
        ..add(blockBytes);

      final flacFile = File(p.join(tempDir.path, 'song.flac'));
      await flacFile.writeAsBytes(flac.toBytes());

      final extracted = await ArtworkService.extractArtwork(flacFile.path);
      expect(extracted, pngBytes);
    });

    test('extracts embedded MP3 ID3v2 APIC artwork and falls back to sidecar',
        () async {
      final jpegBytes = Uint8List.fromList([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46,
      ]);
      final apicPayload = BytesBuilder()
        ..add([0x00]) // encoding
        ..add('image/jpeg\x00'.codeUnits)
        ..add([0x03, 0x00]) // picture type + empty description
        ..add(jpegBytes);
      final apicBytes = apicPayload.toBytes();

      final frame = BytesBuilder()
        ..add('APIC'.codeUnits)
        ..add([
          (apicBytes.length >> 24) & 0xFF,
          (apicBytes.length >> 16) & 0xFF,
          (apicBytes.length >> 8) & 0xFF,
          apicBytes.length & 0xFF,
        ])
        ..add([0, 0]) // flags
        ..add(apicBytes);
      final frameBytes = frame.toBytes();

      final id3 = BytesBuilder()
        ..add('ID3'.codeUnits)
        ..add([3, 0, 0]) // v2.3.0
        ..add([
          (frameBytes.length >> 21) & 0x7F,
          (frameBytes.length >> 14) & 0x7F,
          (frameBytes.length >> 7) & 0x7F,
          frameBytes.length & 0x7F,
        ])
        ..add(frameBytes);

      final mp3File = File(p.join(tempDir.path, 'track.mp3'));
      await mp3File.writeAsBytes(id3.toBytes());

      final extracted = await ArtworkService.extractArtwork(mp3File.path);
      expect(extracted, jpegBytes);

      // Sidecar fallback when audio has no embedded artwork
      final wavFile = File(p.join(tempDir.path, 'plain.wav'));
      await wavFile.writeAsBytes([]);
      final coverFile = File(p.join(tempDir.path, 'cover.jpg'));
      await coverFile.writeAsBytes([1, 2, 3, 4]);

      final sidecar = await ArtworkService.extractArtwork(wavFile.path);
      expect(sidecar, Uint8List.fromList([1, 2, 3, 4]));
    });
  });

  group('Refresh Folders', () {
    late Directory musicDir;
    late File existingFile;

    setUp(() async {
      musicDir = await Directory.systemTemp.createTemp('nozomi_refresh_test_');
      existingFile = File(p.join(musicDir.path, 'Existing Song.mp3'));
      await existingFile.writeAsBytes([1, 2, 3]);
    });

    tearDown(() async {
      try {
        if (await musicDir.exists()) {
          await musicDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    testWidgets('scans watched folders for newly added tracks', (tester) async {
      final fakePlayer = FakeAudioPlayerAdapter();
      final storage = InMemoryLibraryStorage(
        state: LibraryState(
          tracks: [
            TrackItem(
              path: existingFile.path,
              title: 'Existing Song',
              artist: 'Artist A',
            ),
          ],
          playlists: const [],
          watchedFolders: [musicDir.path],
        ),
      );

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: LyricsService(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Existing Song'), findsOneWidget);
      expect(find.text('Brand New Song'), findsNothing);

      // Add a new audio file to the watched folder after app start.
      await tester.runAsync(() async {
        final newFile = File(p.join(musicDir.path, 'Brand New Song.flac'));
        await newFile.writeAsBytes([4, 5, 6]);
      });

      await tester.tap(find.byTooltip('Refresh Folders'));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.text('Brand New Song').evaluate().isNotEmpty) break;
      }

      expect(find.text('Brand New Song'), findsOneWidget);
      expect(storage.state.watchedFolders, [musicDir.path]);
    });

    testWidgets('swiping playlist screen rotates between Master Playlist and folders',
        (tester) async {
      late File songA;
      late File songB;
      final folderA = Directory(p.join(musicDir.path, 'FolderA'));
      final folderB = Directory(p.join(musicDir.path, 'FolderB'));
      await tester.runAsync(() async {
        await folderA.create();
        await folderB.create();
        songA = File(p.join(folderA.path, 'Alpha Song.mp3'));
        songB = File(p.join(folderB.path, 'Beta Song.mp3'));
        await songA.writeAsBytes([1, 2, 3]);
        await songB.writeAsBytes([4, 5, 6]);
      });

      final fakePlayer = FakeAudioPlayerAdapter();
      final storage = InMemoryLibraryStorage(
        state: LibraryState(
          tracks: [
            TrackItem(path: songA.path, title: 'Alpha Song', artist: 'A'),
            TrackItem(path: songB.path, title: 'Beta Song', artist: 'B'),
          ],
          playlists: const [],
          watchedFolders: [folderA.path, folderB.path],
        ),
      );

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        SpotifyLyricsApp(
          playerAdapter: fakePlayer,
          storage: storage,
          lyricsService: LyricsService(storage: storage),
        ),
      );
      await tester.pumpAndSettle();

      // Master Playlist shows both tracks.
      expect(find.text('Alpha Song'), findsOneWidget);
      expect(find.text('Beta Song'), findsOneWidget);

      // Swipe left -> FolderA only.
      await tester.fling(
        find.text('MASTER PLAYLIST • SWIPE TO SWITCH'),
        const Offset(-300, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(find.text('Alpha Song'), findsOneWidget);
      expect(find.text('Beta Song'), findsNothing);

      // Swipe left -> FolderB only.
      await tester.fling(
        find.text('FOLDER • SWIPE TO SWITCH'),
        const Offset(-300, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(find.text('Alpha Song'), findsNothing);
      expect(find.text('Beta Song'), findsOneWidget);

      // Swipe left -> wraps back to Master Playlist.
      await tester.fling(
        find.text('FOLDER • SWIPE TO SWITCH'),
        const Offset(-300, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(find.text('Alpha Song'), findsOneWidget);
      expect(find.text('Beta Song'), findsOneWidget);
    });
  });
}
