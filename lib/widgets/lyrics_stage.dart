import 'package:flutter/material.dart';

import '../models/player_models.dart';
import '../theme/app_theme.dart';

class LyricsStage extends StatefulWidget {
  final TrackItem? currentTrack;
  final LyricsData? lyricsData;
  final int activeLyricIndex;
  final bool isLoading;
  final String statusMessage;
  final Color backdropColor;
  final bool isExpanded;
  final bool isVisible;
  final ValueChanged<Duration> onSeekToLine;
  final VoidCallback onLoadLrcFile;
  final VoidCallback onEditLyrics;
  final VoidCallback onRetryOnline;
  final VoidCallback onToggleExpand;

  const LyricsStage({
    super.key,
    required this.currentTrack,
    required this.lyricsData,
    required this.activeLyricIndex,
    required this.isLoading,
    required this.statusMessage,
    required this.backdropColor,
    required this.isExpanded,
    this.isVisible = true,
    required this.onSeekToLine,
    required this.onLoadLrcFile,
    required this.onEditLyrics,
    required this.onRetryOnline,
    required this.onToggleExpand,
  });

  @override
  State<LyricsStage> createState() => _LyricsStageState();
}

class _LyricsStageState extends State<LyricsStage> with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.isVisible && (widget.lyricsData?.isSynced ?? false)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActiveLine());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.isVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActiveLine());
    }
  }

  @override
  void didChangeMetrics() {
    if (widget.isVisible && (widget.lyricsData?.isSynced ?? false)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActiveLine());
    }
  }

  @override
  void didUpdateWidget(covariant LyricsStage oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.currentTrack?.path != widget.currentTrack?.path ||
        oldWidget.lyricsData != widget.lyricsData) {
      _lineKeys.clear();
    }

    final isSynced = widget.lyricsData?.isSynced ?? false;
    final becameVisible = !oldWidget.isVisible && widget.isVisible;
    if (isSynced &&
        widget.isVisible &&
        (becameVisible ||
            oldWidget.activeLyricIndex != widget.activeLyricIndex ||
            oldWidget.lyricsData != widget.lyricsData)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToActiveLine());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    super.dispose();
  }

  GlobalKey _keyForIndex(int index) {
    return _lineKeys.putIfAbsent(index, () => GlobalKey());
  }

  void _scrollToActiveLine() {
    if (!mounted || !widget.isVisible) return;
    final lyrics = widget.lyricsData;
    if (lyrics == null || !lyrics.isSynced || lyrics.isEmpty) return;

    final activeContext = _lineKeys[widget.activeLyricIndex]?.currentContext;
    if (activeContext != null) {
      Scrollable.ensureVisible(
        activeContext,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
        alignment: 0.42,
      );
      return;
    }

    // Active line is outside the built ListView.builder viewport: jump near it
    // first so its widget builds, then refine with Scrollable.ensureVisible.
    if (_scrollController.hasClients) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final ratio = widget.activeLyricIndex / lyrics.lines.length;
      final estimatedOffset = (ratio * maxExtent).clamp(0.0, maxExtent);
      _scrollController.jumpTo(estimatedOffset);

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.isVisible) return;
        final builtContext = _lineKeys[widget.activeLyricIndex]?.currentContext;
        if (builtContext != null) {
          Scrollable.ensureVisible(
            builtContext,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            alignment: 0.42,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppThemeColors.of(context);
    final track = widget.currentTrack;
    final lyrics = widget.lyricsData;

    final topColor = colors.isDark
        ? widget.backdropColor.withValues(alpha: 0.16)
        : Color.lerp(widget.backdropColor, colors.accent, 0.55)!
            .withValues(alpha: 0.10);
    final midColor = colors.isDark
        ? Colors.black.withValues(alpha: 0.24)
        : colors.panelBackground.withValues(alpha: 0.14);
    final bottomColor = colors.isDark
        ? Colors.black.withValues(alpha: 0.34)
        : colors.panelBackground.withValues(alpha: 0.20);

    final isMobile = MediaQuery.sizeOf(context).width < 900;

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: Image.asset(
              'assets/background.gif',
              fit: BoxFit.cover,
              alignment: isMobile ? Alignment.centerLeft : Alignment.center,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 650),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.panelBorder),
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  topColor,
                  midColor,
                  bottomColor,
                ],
              ),
            ),
            child: Column(
              children: [
                _buildHeader(colors, track, lyrics),
                Divider(height: 1, color: colors.divider),
                Expanded(child: _buildBody(colors, track, lyrics)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    AppThemeColors colors,
    TrackItem? track,
    LyricsData? lyrics,
  ) {
    final isCompact = MediaQuery.sizeOf(context).height < 520;
    return Container(
      color: colors.panelBackground.withValues(
        alpha: colors.isDark ? 0.55 : 0.88,
      ),
      padding: isCompact
          ? const EdgeInsets.fromLTRB(14, 6, 8, 6)
          : const EdgeInsets.fromLTRB(20, 14, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track != null ? 'Lyrics • ${track.title}' : 'Lyrics',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: isCompact ? 14 : 16,
                    fontWeight: FontWeight.bold,
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  lyrics != null && lyrics.isNotEmpty
                      ? lyrics.sourceLabel
                      : (track?.artist ?? 'Play a song to view lyrics'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ],
            ),
          ),
          if (track != null) ...[
            IconButton(
              tooltip: 'Load .lrc / .txt file',
              onPressed: widget.onLoadLrcFile,
              icon: Icon(Icons.upload_file, color: colors.textSecondary, size: 20),
            ),
            IconButton(
              tooltip: 'Paste or edit lyrics',
              onPressed: widget.onEditLyrics,
              icon: Icon(Icons.edit_note, color: colors.textSecondary, size: 22),
            ),
          ],
          IconButton(
            tooltip: widget.isExpanded ? 'Show playlist & lyrics' : 'Expand lyrics',
            onPressed: widget.onToggleExpand,
            icon: Icon(
              widget.isExpanded ? Icons.fullscreen_exit : Icons.fullscreen,
              color: colors.textPrimary,
              size: 22,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    AppThemeColors colors,
    TrackItem? track,
    LyricsData? lyrics,
  ) {
    if (widget.isLoading) {
      return Center(
        child: CircularProgressIndicator(color: colors.accent),
      );
    }

    if (lyrics == null || lyrics.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lyrics_outlined, size: 48, color: colors.textMuted),
              const SizedBox(height: 16),
              Text(
                widget.statusMessage,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  color: colors.textSecondary,
                  height: 1.5,
                ),
              ),
              if (track != null) ...[
                const SizedBox(height: 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: widget.onLoadLrcFile,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('Load .lrc File'),
                    ),
                    OutlinedButton.icon(
                      onPressed: widget.onEditLyrics,
                      icon: const Icon(Icons.edit_note, size: 18),
                      label: const Text('Paste Lyrics'),
                    ),
                    TextButton.icon(
                      onPressed: widget.onRetryOnline,
                      icon: const Icon(Icons.cloud_download_outlined, size: 18),
                      label: const Text('Search Online'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      );
    }

    final lines = lyrics.lines;
    final isCompact = MediaQuery.sizeOf(context).height < 520;
    final horizontalPad = widget.isExpanded ? 64.0 : (isCompact ? 18.0 : 28.0);

    return ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.symmetric(
        horizontal: horizontalPad,
        vertical: isCompact ? 20 : 80,
      ),
      itemCount: lines.length + (lyrics.isSynced ? 0 : 1),
      itemBuilder: (context, index) {
        if (!lyrics.isSynced && index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: colors.lyricsBannerBackground,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Unsynced lyrics — attach an .lrc file for live line-by-line sync.',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ),
          );
        }

        final lineIndex = lyrics.isSynced ? index : index - 1;
        final line = lines[lineIndex];
        final isActive = lyrics.isSynced && lineIndex == widget.activeLyricIndex;
        final isPast = lyrics.isSynced && lineIndex < widget.activeLyricIndex;

        final textColor = !lyrics.isSynced
            ? colors.lyricsUnsynced
            : isActive
                ? colors.lyricsActive
                : isPast
                    ? colors.lyricsPast
                    : colors.lyricsUpcoming;

        final fontSize = !lyrics.isSynced
            ? (isCompact ? 15.0 : (widget.isExpanded ? 24.0 : 18.0))
            : isActive
                ? (isCompact ? 21.0 : (widget.isExpanded ? 34.0 : 26.0))
                : (isCompact ? 15.5 : (widget.isExpanded ? 26.0 : 20.0));

        return Container(
          key: _keyForIndex(lineIndex),
          padding: EdgeInsets.symmetric(vertical: isCompact ? 6 : 10),
          child: MouseRegion(
            cursor: lyrics.isSynced
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              onTap: lyrics.isSynced
                  ? () => widget.onSeekToLine(line.timestamp)
                  : null,
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 220),
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w800,
                  height: 1.28,
                  letterSpacing: -0.4,
                  color: textColor,
                  shadows: [
                    Shadow(
                      color: colors.isDark
                          ? Colors.black.withValues(alpha: 0.75)
                          : Colors.white.withValues(alpha: 0.85),
                      blurRadius: 8,
                    ),
                  ],
                ),
                child: Text(line.text),
              ),
            ),
          ),
        );
      },
    );
  }
}
