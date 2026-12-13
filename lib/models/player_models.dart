class LyricLine {
  final Duration timestamp;
  final String text;

  const LyricLine(this.timestamp, this.text);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LyricLine &&
          timestamp == other.timestamp &&
          text == other.text;

  @override
  int get hashCode => Object.hash(timestamp, text);
}

class LyricsData {
  final List<LyricLine> lines;
  final bool isSynced;
  final String sourceLabel;

  const LyricsData({
    required this.lines,
    required this.isSynced,
    required this.sourceLabel,
  });

  bool get isEmpty => lines.isEmpty;
  bool get isNotEmpty => lines.isNotEmpty;
}

class TrackItem {
  final String path;
  final String title;
  final String artist;

  const TrackItem({
    required this.path,
    required this.title,
    required this.artist,
  });

  Map<String, dynamic> toJson() => {
        'path': path,
        'title': title,
        'artist': artist,
      };

  factory TrackItem.fromJson(Map<String, dynamic> json) {
    return TrackItem(
      path: json['path'] as String,
      title: json['title'] as String? ?? 'Unknown Title',
      artist: json['artist'] as String? ?? 'Unknown Artist',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is TrackItem && path == other.path;

  @override
  int get hashCode => path.hashCode;
}

class UserPlaylist {
  final String id;
  final String name;
  final List<String> trackPaths;

  const UserPlaylist({
    required this.id,
    required this.name,
    required this.trackPaths,
  });

  UserPlaylist copyWith({
    String? id,
    String? name,
    List<String>? trackPaths,
  }) {
    return UserPlaylist(
      id: id ?? this.id,
      name: name ?? this.name,
      trackPaths: trackPaths ?? this.trackPaths,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'trackPaths': trackPaths,
      };

  factory UserPlaylist.fromJson(Map<String, dynamic> json) {
    return UserPlaylist(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Untitled Playlist',
      trackPaths: (json['trackPaths'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

enum PlaybackRepeatMode { off, all, one }
