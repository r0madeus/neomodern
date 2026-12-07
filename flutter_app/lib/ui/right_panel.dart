import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/tinted_backdrop.dart';
import 'package:neomodern/ui/track_menu.dart';
import 'package:neomodern/ui/widgets/lyrics_timing_control.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';

enum RightPanelTab { nowPlaying, queue, lyrics }

class RightPanel extends StatefulWidget {
  const RightPanel({
    super.key,
    required this.controller,
    required this.activeTab,
    required this.onTabChanged,
    required this.onClose,
    this.onOpenArtist,
    this.onOpenAlbum,
    this.width = 340,
  });

  final PlayerController controller;
  final RightPanelTab activeTab;
  final ValueChanged<RightPanelTab> onTabChanged;
  final VoidCallback onClose;
  final ValueChanged<String>? onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenAlbum;
  final double width;

  @override
  State<RightPanel> createState() => _RightPanelState();
}

class _RightPanelState extends State<RightPanel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enterController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );

  late final Animation<double> _fade = CurvedAnimation(
    parent: _enterController,
    curve: Curves.easeOut,
  );

  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0.03, 0),
    end: Offset.zero,
  ).animate(
    CurvedAnimation(
      parent: _enterController,
      curve: Curves.easeOutCubic,
    ),
  );

  @override
  void initState() {
    super.initState();
    _enterController.forward();
  }

  @override
  void dispose() {
    _enterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    Widget panel = Container(
      width: widget.width,
      decoration: const BoxDecoration(
        color: AppTheme.sidebar,
        border: Border(
          left: BorderSide(color: AppTheme.hairline),
        ),
      ),
      child: switch (widget.activeTab) {
        RightPanelTab.nowPlaying => _NowPlayingSide(
            controller: widget.controller,
            onShowLyrics: () => widget.onTabChanged(RightPanelTab.lyrics),
            onOpenQueue: () => widget.onTabChanged(RightPanelTab.queue),
            onClose: widget.onClose,
            onOpenArtist: widget.onOpenArtist,
            onOpenAlbum: widget.onOpenAlbum,
          ),
        RightPanelTab.queue => _QueueSide(
            controller: widget.controller,
            onClose: widget.onClose,
            onOpenArtist: widget.onOpenArtist,
            onOpenAlbum: widget.onOpenAlbum,
          ),
        RightPanelTab.lyrics => _LyricsSide(
            controller: widget.controller,
            onClose: widget.onClose,
          ),
      },
    );

    if (!disableAnimations) {
      panel = FadeTransition(
        opacity: _fade,
        child: SlideTransition(
          position: _slide,
          child: panel,
        ),
      );
    }

    return panel;
  }
}

class _NowPlayingSide extends StatefulWidget {
  const _NowPlayingSide({
    required this.controller,
    required this.onShowLyrics,
    required this.onOpenQueue,
    required this.onClose,
    this.onOpenArtist,
    this.onOpenAlbum,
  });

  final PlayerController controller;
  final VoidCallback onShowLyrics;
  final VoidCallback onOpenQueue;
  final VoidCallback onClose;
  final ValueChanged<String>? onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenAlbum;

  @override
  State<_NowPlayingSide> createState() => _NowPlayingSideState();
}

class _NowPlayingSideState extends State<_NowPlayingSide> {
  bool _nextHovered = false;
  bool _showLyricsHovered = false;

  int _findActiveIndex(List<UiSyncedLine> lines, double posSeconds) {
    final posMs = (posSeconds * 1000).round();
    var active = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].timeMs.toInt() <= posMs) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final snap = ctrl.snapshot;
    final cur = snap.current;
    final currentRow = ctrl.currentTrackRow;
    final albumTitle = (currentRow != null && currentRow.album.isNotEmpty)
        ? currentRow.album
        : t('Now Playing');
    final albumId = currentRow?.albumId;

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
      child: Row(
        children: [
          Expanded(
            child: HoverLinkText(
              text: albumTitle,
              onTap: albumId != null && widget.onOpenAlbum != null
                  ? () => widget.onOpenAlbum!(albumId)
                  : null,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc100,
              ),
            ),
          ),
          IconButton(
            tooltip: t('Close panel'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            icon: const Icon(
              AppIcons.close,
              size: 18,
              color: AppTheme.zinc400,
            ),
            onPressed: widget.onClose,
          ),
        ],
      ),
    );

    if (cur == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  t('Nothing playing'),
                  textAlign: TextAlign.center,
                  style:
                      const TextStyle(color: AppTheme.zinc400, fontSize: 13.5),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final tint = tintFromColor(ctrl.currentCoverColor);
    final isLocalTrack =
        !cur.path.startsWith('http://') && !cur.path.startsWith('https://');
    final lyrics = ctrl.currentLyrics;
    final hasLyrics = lyrics != null &&
        lyrics.found &&
        !lyrics.isInstrumental &&
        (lyrics.syncedLines.isNotEmpty ||
            (lyrics.plainText?.trim().isNotEmpty ?? false));
    final next = snap.nextTrack;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        Expanded(
          child: SmoothScrollWrapper(
            builder: (context, scrollController) => ListView(
              controller: scrollController,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              children: [
                Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          ),
          child: AspectRatio(
            aspectRatio: 1,
            child: CoverArt(
              path: ctrl.currentCoverPath,
              borderRadius: AppTheme.radiusXs,
              iconSize: 64,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HoverLinkText(
                    text: cur.title,
                    maxLines: 2,
                    onTap: currentRow?.albumId != null &&
                            widget.onOpenAlbum != null
                        ? () => widget.onOpenAlbum!(currentRow!.albumId!)
                        : null,
                    style: AppTheme.displayStyle(
                      fontSize: 20,
                      height: 1.2,
                      color: AppTheme.editorialPaper,
                    ),
                  ),
                  const SizedBox(height: 3),
                  HoverLinkText(
                    text: cur.artist.isNotEmpty
                        ? cur.artist
                        : t('Unknown Artist'),
                    onTap: cur.artist.isNotEmpty && widget.onOpenArtist != null
                        ? () => widget.onOpenArtist!(cur.artist)
                        : null,
                    style: const TextStyle(
                      fontSize: 14,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ],
              ),
            ),
            if (isLocalTrack) ...[
              const SizedBox(width: 8),
              AnimatedSaveButton(
                isSaved: ctrl.isCurrentFavorite,
                size: 20,
                onPressed: ctrl.toggleCurrentFavorite,
              ),
            ],
          ],
        ),
        if (hasLyrics) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: tint.surface,
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      t('Lyrics preview'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.white.withValues(alpha: 0.90),
                      ),
                    ),
                    const Spacer(),
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      onEnter: (_) => setState(() => _showLyricsHovered = true),
                      onExit: (_) => setState(() => _showLyricsHovered = false),
                      child: GestureDetector(
                        onTap: widget.onShowLyrics,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _showLyricsHovered
                                ? Colors.black.withValues(alpha: 0.40)
                                : Colors.black.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                          ),
                          child: Text(
                            t('Show lyrics'),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.white.withValues(alpha: 0.92),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onShowLyrics,
                  child: _LyricsPreviewLines(
                    lyrics: lyrics,
                    positionNotifier: ctrl.positionNotifier,
                    dimColor: tint.dim,
                    findActiveIndex: (lines, pos) =>
                        _findActiveIndex(lines, pos + ctrl.lyricsOffsetSeconds),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (next != null) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppTheme.zinc900.withValues(alpha: 0.90),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.zinc800),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      t('Next in queue'),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    const Spacer(),
                    HoverLinkText(
                      text: t('Open queue'),
                      onTap: widget.onOpenQueue,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  onEnter: (_) => setState(() => _nextHovered = true),
                  onExit: (_) => setState(() => _nextHovered = false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: ctrl.next,
                    child: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: _nextHovered
                            ? AppTheme.zinc800.withValues(alpha: 0.80)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 48,
                            height: 48,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                CoverArt(
                                  path: ctrl.trackCoverCached(next.path),
                                  size: 48,
                                  borderRadius: AppTheme.radiusXs,
                                  iconSize: 20,
                                ),
                                AnimatedOpacity(
                                  opacity: _nextHovered ? 1.0 : 0.0,
                                  duration: const Duration(milliseconds: 150),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color:
                                          Colors.black.withValues(alpha: 0.50),
                                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                                    ),
                                    alignment: Alignment.center,
                                    child: const Icon(
                                      AppIcons.play,
                                      size: 22,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  next.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    color: AppTheme.zinc100,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  next.artist.isNotEmpty
                                      ? next.artist
                                      : t('Unknown Artist'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
            ),
          ),
        ),
      ],
    );
  }
}

class _LyricsPreviewLines extends StatelessWidget {
  const _LyricsPreviewLines({
    required this.lyrics,
    required this.positionNotifier,
    required this.dimColor,
    required this.findActiveIndex,
  });

  final UiLyrics lyrics;
  final ValueNotifier<double> positionNotifier;
  final Color dimColor;
  final int Function(List<UiSyncedLine>, double) findActiveIndex;

  @override
  Widget build(BuildContext context) {
    if (lyrics.syncedLines.isEmpty) {
      final plainLines = (lyrics.plainText ?? '')
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .take(4)
          .toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < plainLines.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            Text(
              plainLines[i],
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                height: 1.35,
                fontWeight: FontWeight.w700,
                color: i == 0 ? Colors.white : dimColor,
              ),
            ),
          ],
        ],
      );
    }

    return ValueListenableBuilder<double>(
      valueListenable: positionNotifier,
      builder: (context, pos, _) {
        final lines = lyrics.syncedLines;
        final activeIdx = findActiveIndex(lines, pos);
        final start = activeIdx < 0 ? 0 : activeIdx;
        final end = (start + 4).clamp(0, lines.length);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = start; i < end; i++) ...[
              if (i > start) const SizedBox(height: 6),
              Text(
                lines[i].text.trim().isEmpty ? '♪' : lines[i].text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  height: 1.35,
                  fontWeight: FontWeight.w700,
                  color: (activeIdx >= 0 && i == activeIdx)
                      ? Colors.white
                      : dimColor,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _LyricsSide extends StatefulWidget {
  const _LyricsSide({
    required this.controller,
    required this.onClose,
  });

  final PlayerController controller;
  final VoidCallback onClose;

  @override
  State<_LyricsSide> createState() => _LyricsSideState();
}

class _LyricsSideState extends State<_LyricsSide> {
  final SmoothScrollController _scrollCtrl = SmoothScrollController();
  List<GlobalKey> _lineKeys = const [];
  String? _lastKeyedTrack;
  int _lastKeyCount = 0;
  int _lastActiveIdx = -1;
  bool _follow = true;
  bool _sharingLyrics = false;
  bool _showTimingBar = false;

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _ensureKeys(String? path, int count) {
    if (path != _lastKeyedTrack || count != _lastKeyCount) {
      if (path != _lastKeyedTrack) {
        _showTimingBar = false;
      }
      _lastKeyedTrack = path;
      _lastKeyCount = count;
      _lastActiveIdx = -1;
      _follow = true;
      _lineKeys = List.generate(count, (_) => GlobalKey());
    }
  }

  void _scrollToActive(int idx, {bool force = false}) {
    if (!_follow && !force) return;
    if (idx < 0 || idx >= _lineKeys.length) return;
    if (!force && idx == _lastActiveIdx) return;
    final isInitial = _lastActiveIdx == -1;
    _lastActiveIdx = idx;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _lineKeys[idx].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.35,
          duration: isInitial
              ? Duration.zero
              : const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
        return;
      }
      // Line is outside ListView.builder's viewport (e.g. opening Lyrics mid-song):
      // jump to an estimated offset first so Flutter builds the item, then refine.
      if (!_scrollCtrl.hasClients || _lineKeys.isEmpty) return;
      final pos = _scrollCtrl.position;
      final approxExtent = pos.maxScrollExtent > 0
          ? (pos.maxScrollExtent * (idx / _lineKeys.length))
          : (idx * 56.0);
      final target = (approxExtent - pos.viewportDimension * 0.25).clamp(
        pos.minScrollExtent,
        pos.maxScrollExtent,
      );
      _scrollCtrl.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || idx >= _lineKeys.length) return;
        final builtCtx = _lineKeys[idx].currentContext;
        if (builtCtx != null) {
          Scrollable.ensureVisible(
            builtCtx,
            alignment: 0.35,
            duration: Duration.zero,
          );
        }
      });
    });
  }

  int _findActiveIndex(List<UiSyncedLine> lines, double posSeconds) {
    final posMs = (posSeconds * 1000).round();
    var active = -1;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].timeMs.toInt() <= posMs) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }

  String _formatLrcContent(UiLyrics lyrics) {
    if (lyrics.syncedLines.isNotEmpty) {
      final buf = StringBuffer();
      for (final line in lyrics.syncedLines) {
        final msTotal = line.timeMs.toInt().clamp(0, 359999999);
        final mins = msTotal ~/ 60000;
        final secs = (msTotal % 60000) ~/ 1000;
        final hundredths = (msTotal % 1000) ~/ 10;
        buf.writeln(
          '[${mins.toString().padLeft(2, '0')}:'
          '${secs.toString().padLeft(2, '0')}.'
          '${hundredths.toString().padLeft(2, '0')}]${line.text}',
        );
      }
      return buf.toString();
    }
    return lyrics.plainText ?? '';
  }

  Future<void> _saveLrc(
    BuildContext context,
    PlayerController ctrl,
    String trackPath,
    UiLyrics lyrics,
  ) async {
    final content = _formatLrcContent(lyrics).trim();
    if (content.isEmpty) return;
    try {
      final savedPath = await ctrl.saveCurrentLyricsLrc(trackPath, content);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t('Saved .lrc to {path}', {'path': savedPath})),
          behavior: SnackBarBehavior.floating,
          width: 360,
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          behavior: SnackBarBehavior.floating,
          width: 360,
        ),
      );
    }
  }

  Future<void> _attachLrcFile(
    BuildContext context,
    PlayerController ctrl,
    String audioPath,
  ) async {
    final files = await FilePicker.pickFiles(
      dialogTitle: t('Attach .lrc file'),
      type: FileType.custom,
      allowedExtensions: const ['lrc', 'txt'],
    );
    if (files.isEmpty) return;
    final lrcPath = files.first.path;
    if (lrcPath == null || lrcPath.isEmpty) return;
    await ctrl.attachLyricsFile(audioPath, lrcPath);
    if (!context.mounted) return;
    final err = ctrl.lastError;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          err ?? t('Attached .lrc file'),
        ),
        behavior: SnackBarBehavior.floating,
        width: 340,
      ),
    );
  }

  Future<void> _shareLyrics(
    BuildContext context,
    PlayerController ctrl,
  ) async {
    if (_sharingLyrics) return;
    setState(() => _sharingLyrics = true);
    try {
      await ctrl.shareLyrics();
      if (!context.mounted) return;
      final status = ctrl.lyricsShareStatus;
      final msg = switch (status?.outcome) {
        'published' => t('Shared lyrics to LRCLIB'),
        'cancelled' => t('Lyrics sharing cancelled'),
        _ => ctrl.lastError ??
            (status?.reason != null
                ? t('Cannot share lyrics: {reason}', {'reason': status!.reason!})
                : t('Lyrics share finished')),
      };
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          width: 340,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _sharingLyrics = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final current = ctrl.snapshot.current;

    if (current == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    t('Lyrics'),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.zinc100,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: t('Close panel'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 28, minHeight: 28),
                  icon: const Icon(
                    AppIcons.close,
                    size: 18,
                    color: AppTheme.zinc400,
                  ),
                  onPressed: widget.onClose,
                ),
              ],
            ),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  t('Play a track to view lyrics.'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppTheme.zinc400, fontSize: 13),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final tint = tintFromColor(ctrl.currentCoverColor);
    final isLocalTrack = !current.path.startsWith('http://') &&
        !current.path.startsWith('https://');
    final lyrics = ctrl.currentLyrics;
    final canSaveLrc = isLocalTrack &&
        lyrics != null &&
        lyrics.found &&
        !lyrics.isInstrumental &&
        lyrics.source != 'Local .lrc' &&
        (lyrics.syncedLines.isNotEmpty ||
            (lyrics.plainText?.trim().isNotEmpty ?? false));

    return TintedBackdrop.solid(
      color: tint.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    current.artist.isNotEmpty
                        ? '${current.title} · ${current.artist}'
                        : current.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withValues(alpha: 0.90),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                if (_sharingLyrics)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white.withValues(alpha: 0.80),
                      ),
                    ),
                  ),
                PopupMenuButton<String>(
                  tooltip: t('Lyrics options'),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 28, minHeight: 28),
                  icon: Icon(
                    AppIcons.more,
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.80),
                  ),
                  color: AppTheme.zinc900,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    side: const BorderSide(color: AppTheme.hairline),
                  ),
                  onSelected: (action) {
                    switch (action) {
                      case 'timing':
                        setState(() => _showTimingBar = !_showTimingBar);
                      case 'refresh':
                        if (!ctrl.lyricsLoading) {
                          unawaited(ctrl.refreshLyricsForCurrent());
                        }
                      case 'save_lrc':
                        if (lyrics != null) {
                          unawaited(_saveLrc(context, ctrl, current.path, lyrics));
                        }
                      case 'attach_lrc':
                        unawaited(_attachLrcFile(context, ctrl, current.path));
                      case 'share_lrclib':
                        if (!_sharingLyrics) {
                          unawaited(_shareLyrics(context, ctrl));
                        }
                    }
                  },
                  itemBuilder: (_) {
                    final hasSynced = lyrics != null &&
                        lyrics.found &&
                        !lyrics.isInstrumental &&
                        lyrics.syncedLines.isNotEmpty;
                    final offsetMs = ctrl.lyricsOffsetMs;
                    final offsetLabel = offsetMs == 0
                        ? t('Lyrics timing')
                        : '${t('Lyrics timing')} (${offsetMs > 0 ? '+' : ''}${(offsetMs / 1000).toStringAsFixed(2)}s)';
                    return [
                      if (lyrics?.source != null) ...[
                        PopupMenuItem<String>(
                          enabled: false,
                          height: 30,
                          child: Text(
                            t('Source: {source}', {'source': lyrics!.source!}),
                            style: AppTheme.monoStyle(
                              fontSize: 11,
                              color: AppTheme.zinc400,
                            ),
                          ),
                        ),
                        const PopupMenuDivider(height: 8),
                      ],
                      if (hasSynced)
                        PopupMenuItem<String>(
                          value: 'timing',
                          child: Row(
                            children: [
                              Icon(
                                AppIcons.timer,
                                size: 16,
                                color: _showTimingBar || offsetMs != 0
                                    ? AppTheme.editorialPaper
                                    : AppTheme.zinc400,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                offsetLabel,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                            ],
                          ),
                        ),
                      PopupMenuItem<String>(
                        value: 'refresh',
                        enabled: !ctrl.lyricsLoading,
                        child: Row(
                          children: [
                            const Icon(
                              AppIcons.refresh,
                              size: 16,
                              color: AppTheme.zinc400,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              t('Refresh lyrics'),
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppTheme.zinc100,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (canSaveLrc)
                        PopupMenuItem<String>(
                          value: 'save_lrc',
                          child: Row(
                            children: [
                              const Icon(
                                AppIcons.save,
                                size: 16,
                                color: AppTheme.zinc400,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                t('Save .lrc'),
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (isLocalTrack) ...[
                        PopupMenuItem<String>(
                          value: 'attach_lrc',
                          child: Row(
                            children: [
                              const Icon(
                                AppIcons.attach,
                                size: 16,
                                color: AppTheme.zinc400,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                t('Attach .lrc file'),
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                            ],
                          ),
                        ),
                        PopupMenuItem<String>(
                          value: 'share_lrclib',
                          enabled: !_sharingLyrics,
                          child: Row(
                            children: [
                              const Icon(
                                AppIcons.cloud,
                                size: 16,
                                color: AppTheme.zinc400,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                t('Share lyrics to LRCLIB'),
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ];
                  },
                ),
                IconButton(
                  tooltip: t('Close panel'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 28, minHeight: 28),
                  icon: Icon(
                    AppIcons.close,
                    size: 18,
                    color: Colors.white.withValues(alpha: 0.80),
                  ),
                  onPressed: widget.onClose,
                ),
              ],
            ),
          ),
          LyricsTimingPill(
            visible: _showTimingBar &&
                lyrics != null &&
                lyrics.found &&
                !lyrics.isInstrumental &&
                lyrics.syncedLines.isNotEmpty,
            offsetMs: ctrl.lyricsOffsetMs,
            onAdjustMs: ctrl.adjustLyricsOffsetMs,
            onReset: ctrl.resetLyricsOffset,
          ),
          Expanded(
            child: _buildLyricsBody(ctrl, current.path, lyrics, tint),
          ),
        ],
      ),
    );
  }

  Widget _buildLyricsBody(
    PlayerController ctrl,
    String path,
    UiLyrics? lyrics,
    CoverTint tint,
  ) {
    if (ctrl.lyricsLoading && lyrics == null) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    if (lyrics == null || !lyrics.found) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                AppIcons.lyrics,
                size: 36,
                color: tint.dim,
              ),
              const SizedBox(height: 10),
              Text(
                ctrl.offlineMode
                    ? t('No local lyrics found (Offline Mode is on).')
                    : t('No lyrics found for this track.'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: Colors.white.withValues(alpha: 0.80),
                ),
              ),
              const SizedBox(height: 14),
              TextButton.icon(
                onPressed: ctrl.lyricsLoading ? null : ctrl.refreshLyrics,
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.black.withValues(alpha: 0.25),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                ),
                icon: const Icon(AppIcons.refresh, size: 15),
                label: Text(t('Retry')),
              ),
            ],
          ),
        ),
      );
    }

    if (lyrics.isInstrumental) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            '♪ ${t('Instrumental')}',
            style: AppTheme.displayStyle(
              fontSize: 20,
              color: tint.dim,
            ),
          ),
        ),
      );
    }

    if (lyrics.syncedLines.isNotEmpty) {
      final lines = lyrics.syncedLines;
      _ensureKeys(path, lines.length);

      return ValueListenableBuilder<double>(
        valueListenable: ctrl.positionNotifier,
        builder: (context, pos, _) {
          final activeIdx =
              _findActiveIndex(lines, pos + ctrl.lyricsOffsetSeconds);
          if (activeIdx >= 0 && _follow) {
            _scrollToActive(activeIdx);
          }

          return Stack(
            children: [
              Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent && _follow) {
                    setState(() => _follow = false);
                  }
                },
                child: NotificationListener<UserScrollNotification>(
                  onNotification: (notification) {
                    if (_follow) {
                      setState(() => _follow = false);
                    }
                    return false;
                  },
                  child: ShaderMask(
                    shaderCallback: (bounds) => const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        Colors.black,
                        Colors.black,
                        Colors.transparent,
                      ],
                      stops: [0.0, 0.05, 0.88, 1.0],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: SmoothScrollWrapper(
                      controller: _scrollCtrl,
                      child: ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.fromLTRB(18, 22, 18, 140),
                      itemCount: lines.length,
                      itemBuilder: (context, index) {
                        final line = lines[index];
                        final isActive = index == activeIdx;
                        final isPast = activeIdx >= 0 && index < activeIdx;
                        final isBlank = line.text.trim().isEmpty;
                        final display = isBlank ? '♪' : line.text;

                        final color = isActive
                            ? Colors.white
                            : isPast
                                ? Colors.white.withValues(alpha: 0.50)
                                : tint.dim;

                        return Padding(
                          key: _lineKeys[index],
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                setState(() => _follow = true);
                                final target = (line.timeMs.toInt() / 1000.0 -
                                        ctrl.lyricsOffsetSeconds)
                                    .clamp(0.0, double.infinity)
                                    .toDouble();
                                unawaited(ctrl.seek(target));
                              },
                              child: AnimatedScale(
                                scale: isActive && !isBlank ? 1.02 : 1.0,
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOutCubic,
                                alignment: Alignment.centerLeft,
                                child: AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 300),
                                  style: AppTheme.displayStyle(
                                    fontSize: isBlank ? 18 : 22,
                                    height: 1.28,
                                    fontWeight: FontWeight.w400,
                                    fontStyle: isActive && !isBlank
                                        ? FontStyle.italic
                                        : FontStyle.normal,
                                    color: color,
                                  ),
                                  child: Text(display),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 14,
                child: Center(
                  child: AnimatedSlide(
                    offset: _follow ? const Offset(0, 1.5) : Offset.zero,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    child: AnimatedOpacity(
                      opacity: _follow ? 0.0 : 1.0,
                      duration: const Duration(milliseconds: 180),
                      child: IgnorePointer(
                        ignoring: _follow,
                        child: Material(
                          color: Colors.white,
                          elevation: 8,
                          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                            onTap: () {
                              setState(() => _follow = true);
                              if (activeIdx >= 0) {
                                _scrollToActive(activeIdx, force: true);
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 8,
                              ),
                              child: Text(
                                t('Sync'),
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.zinc950,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      );
    }

    final plainLines = (lyrics.plainText ?? '').split('\n');
    return ShaderMask(
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.transparent,
          Colors.black,
          Colors.black,
          Colors.transparent,
        ],
        stops: [0.0, 0.05, 0.88, 1.0],
      ).createShader(bounds),
      blendMode: BlendMode.dstIn,
      child: SmoothScrollWrapper(
        builder: (context, scrollController) => ListView.builder(
          controller: scrollController,
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 36),
          itemCount: plainLines.length,
          itemBuilder: (context, index) {
            final line = plainLines[index].trim();
            if (line.isEmpty) {
              return const SizedBox(height: 12);
            }
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: SelectableText(
                line,
                style: const TextStyle(
                  fontSize: 22,
                  height: 1.32,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

enum _QueueSubTab { queue, recent }

class _QueueSide extends StatefulWidget {
  const _QueueSide({
    required this.controller,
    required this.onClose,
    this.onOpenArtist,
    this.onOpenAlbum,
  });

  final PlayerController controller;
  final VoidCallback onClose;
  final ValueChanged<String>? onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenAlbum;

  @override
  State<_QueueSide> createState() => _QueueSideState();
}

class _QueueSideState extends State<_QueueSide> {
  _QueueSubTab _subTab = _QueueSubTab.queue;
  List<UiRecentListenEvent>? _fallbackRecent;
  bool _loadingRecent = false;

  void _selectSubTab(_QueueSubTab next) {
    if (_subTab == next) return;
    setState(() => _subTab = next);
    if (next == _QueueSubTab.recent) {
      unawaited(_ensureRecentLoaded());
    }
  }

  Future<void> _ensureRecentLoaded() async {
    final ctrl = widget.controller;
    final homeRecent = ctrl.homeFeed?.recentlyPlayedTracks;
    if ((homeRecent != null && homeRecent.isNotEmpty) || !ctrl.initialized) {
      return;
    }
    setState(() => _loadingRecent = true);
    try {
      final summary = await ctrl.fetchStatsRange();
      if (mounted) {
        setState(() {
          _fallbackRecent = summary.recentEvents.take(30).toList();
          _loadingRecent = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingRecent = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 10, 0),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: AppTheme.zinc800.withValues(alpha: 0.80),
              ),
            ),
          ),
          child: Row(
            children: [
              _QueueTabHeaderButton(
                label: t('Queue'),
                active: _subTab == _QueueSubTab.queue,
                onTap: () => _selectSubTab(_QueueSubTab.queue),
              ),
              const SizedBox(width: 16),
              _QueueTabHeaderButton(
                label: t('Recently played'),
                active: _subTab == _QueueSubTab.recent,
                onTap: () => _selectSubTab(_QueueSubTab.recent),
              ),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: IconButton(
                  tooltip: t('Close panel'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 28, minHeight: 28),
                  icon: const Icon(
                    AppIcons.close,
                    size: 18,
                    color: AppTheme.zinc400,
                  ),
                  onPressed: widget.onClose,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _subTab == _QueueSubTab.queue
              ? _buildQueueBody(ctrl)
              : _buildRecentBody(ctrl),
        ),
      ],
    );
  }

  Widget _buildQueueBody(PlayerController controller) {
    final snap = controller.snapshot;
    final count = snap.queueLength;
    final currentIndex = snap.currentIndex;

    if (count == 0) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t('Queue is empty.'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppTheme.zinc400,
              fontSize: 13.5,
            ),
          ),
        ),
      );
    }

    final upNextStart = currentIndex != null ? currentIndex + 1 : 0;
    final upNextCount = (count - upNextStart).clamp(0, count);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 6),
          child: Row(
            children: [
              Text(
                t('Queue ({n})', {'n': count}),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.zinc400,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: controller.clearQueuedTracks,
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.zinc400,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                ),
                child: Text(
                  t('Clear Added'),
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
        ),
        if (snap.current != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
            child: Text(
              t('Now playing'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc400,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Container(
              height: 56,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: AppTheme.accent950.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              ),
              child: Row(
                children: [
                  CoverArt(
                    path: controller.currentCoverPath,
                    size: 40,
                    borderRadius: 4,
                    iconSize: 18,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        HoverLinkText(
                          text: snap.current!.title,
                          onTap: widget.onOpenAlbum != null
                              ? () async {
                                  final albumId = await controller
                                      .resolveAlbumIdForTrack(snap.current!);
                                  if (albumId != null) {
                                    widget.onOpenAlbum!(albumId);
                                  }
                                }
                              : null,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.accent400,
                          ),
                        ),
                        const SizedBox(height: 1),
                        HoverLinkText(
                          text: snap.current!.artist.isNotEmpty
                              ? snap.current!.artist
                              : t('Unknown Artist'),
                          onTap: snap.current!.artist.isNotEmpty &&
                                  widget.onOpenArtist != null
                              ? () => widget.onOpenArtist!(snap.current!.artist)
                              : null,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (controller.isPlaying) ...[
                    const SizedBox(width: 8),
                    const EqualizerIndicator(
                      playing: true,
                      color: AppTheme.accent400,
                      height: 14,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          child: Text(
            t('Next up'),
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.zinc400,
            ),
          ),
        ),
        Expanded(
          child: upNextCount == 0
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                  child: Text(
                    t('Nothing after this song.'),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.zinc500,
                    ),
                  ),
                )
              : SmoothScrollWrapper(
                  builder: (context, scrollController) =>
                      ReorderableListView.builder(
                    scrollController: scrollController,
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                    itemCount: upNextCount,
                    itemExtent: 56,
                    onReorderItem: (oldIdx, newIdx) {
                      final from = upNextStart + oldIdx;
                      final to = upNextStart + newIdx;
                      controller.moveQueueItem(from, to);
                    },
                    itemBuilder: (context, localIdx) {
                      final queueIdx = upNextStart + localIdx;
                      final item = controller.queueTrackAt(queueIdx);
                      if (item == null) {
                        return Padding(
                          key: ValueKey('queue-loading-$queueIdx'),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              t('Loading...'),
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.zinc500,
                              ),
                            ),
                          ),
                        );
                      }
                      return _QueueUpNextRow(
                        key: ValueKey('queue-${item.id}-$queueIdx'),
                        dragIndex: localIdx,
                        item: item,
                        coverPath: controller.trackCoverCached(item.path),
                        onPlay: () => controller.playIndex(queueIdx),
                        onRemove: () => controller.removeFromQueue(queueIdx),
                        onOpenArtist: widget.onOpenArtist,
                        onOpenAlbum: widget.onOpenAlbum != null
                            ? () async {
                                final albumId = await controller
                                    .resolveAlbumIdForTrack(item);
                                if (albumId != null) {
                                  widget.onOpenAlbum!(albumId);
                                }
                              }
                            : null,
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildRecentBody(PlayerController ctrl) {
    final homeRecent = ctrl.homeFeed?.recentlyPlayedTracks ?? const [];
    if (_loadingRecent && homeRecent.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (homeRecent.isNotEmpty) {
      return SmoothScrollWrapper(
        builder: (context, scrollController) => ListView.builder(
          controller: scrollController,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          itemCount: homeRecent.length,
          itemExtent: 56,
          itemBuilder: (context, index) {
            final row = homeRecent[index].track;
            return _RecentSideRow(
              title: row.title,
              artist: row.artist,
              coverPath: row.cover,
              path: row.path,
              track: row,
              controller: ctrl,
              onPlay: () => ctrl.playTracks([row.path], 0),
              onOpenArtist: widget.onOpenArtist,
              onOpenAlbum: widget.onOpenAlbum,
            );
          },
        ),
      );
    }

    final events = _fallbackRecent ?? const [];
    if (events.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t('Nothing playing.'),
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppTheme.zinc400,
              fontSize: 13.5,
            ),
          ),
        ),
      );
    }

    return SmoothScrollWrapper(
      builder: (context, scrollController) => ListView.builder(
        controller: scrollController,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        itemCount: events.length,
        itemExtent: 56,
        itemBuilder: (context, index) {
          final ev = events[index];
          final isLocal =
              !ev.path.startsWith('http://') && !ev.path.startsWith('https://');
          final fallbackRow = UiTrackRow(
            id: ev.trackId ?? -1,
            title: ev.title,
            artist: ev.artist,
            album: ev.album,
            path: ev.path,
            cover: ev.cover,
            plays: 0,
          );
          return _RecentSideRow(
            title: ev.title,
            artist: ev.artist,
            coverPath: ev.cover,
            path: ev.path,
            track: fallbackRow,
            controller: ctrl,
            onPlay: isLocal ? () => ctrl.playTracks([ev.path], 0) : null,
            onOpenArtist: widget.onOpenArtist,
            onOpenAlbum: widget.onOpenAlbum,
          );
        },
      ),
    );
  }
}

class _QueueTabHeaderButton extends StatefulWidget {
  const _QueueTabHeaderButton({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_QueueTabHeaderButton> createState() => _QueueTabHeaderButtonState();
}

class _QueueTabHeaderButtonState extends State<_QueueTabHeaderButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                width: 2,
                color:
                    widget.active ? AppTheme.accent500 : Colors.transparent,
              ),
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: widget.active
                  ? Colors.white
                  : (_hovered ? AppTheme.zinc200 : AppTheme.zinc400),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentSideRow extends StatefulWidget {
  const _RecentSideRow({
    required this.title,
    required this.artist,
    required this.coverPath,
    required this.path,
    required this.track,
    required this.controller,
    required this.onPlay,
    this.onOpenArtist,
    this.onOpenAlbum,
  });

  final String title;
  final String artist;
  final String? coverPath;
  final String path;
  final UiTrackRow track;
  final PlayerController controller;
  final VoidCallback? onPlay;
  final ValueChanged<String>? onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenAlbum;

  @override
  State<_RecentSideRow> createState() => _RecentSideRowState();
}

class _RecentSideRowState extends State<_RecentSideRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onPlay != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPlay,
        onSecondaryTapDown: (d) => TrackMenu.show(
          context: context,
          globalPosition: d.globalPosition,
          track: widget.track,
          controller: widget.controller,
          onPlay: widget.onPlay,
          onOpenArtist: widget.onOpenArtist,
          onOpenAlbum: widget.onOpenAlbum,
        ),
        child: Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? AppTheme.zinc800.withValues(alpha: 0.60)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          ),
          child: Row(
            children: [
              CoverArt(
                path: widget.coverPath,
                size: 40,
                borderRadius: 4,
                iconSize: 16,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HoverLinkText(
                      text: widget.title,
                      onTap: widget.track.albumId != null &&
                              widget.onOpenAlbum != null
                          ? () => widget.onOpenAlbum!(widget.track.albumId!)
                          : widget.onPlay,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.zinc200,
                      ),
                    ),
                    const SizedBox(height: 1),
                    HoverLinkText(
                      text: widget.artist.isNotEmpty
                          ? widget.artist
                          : t('Unknown Artist'),
                      onTap: widget.artist.isNotEmpty &&
                              widget.onOpenArtist != null
                          ? () => widget.onOpenArtist!(widget.artist)
                          : null,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QueueUpNextRow extends StatefulWidget {
  const _QueueUpNextRow({
    super.key,
    required this.dragIndex,
    required this.item,
    required this.coverPath,
    required this.onPlay,
    required this.onRemove,
    this.onOpenArtist,
    this.onOpenAlbum,
  });

  final int dragIndex;
  final UiTrackInfo item;
  final String? coverPath;
  final VoidCallback onPlay;
  final VoidCallback onRemove;
  final ValueChanged<String>? onOpenArtist;
  final VoidCallback? onOpenAlbum;

  @override
  State<_QueueUpNextRow> createState() => _QueueUpNextRowState();
}

class _QueueUpNextRowState extends State<_QueueUpNextRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: Colors.transparent,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPlay,
          child: Container(
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: _hovered
                  ? AppTheme.zinc800.withValues(alpha: 0.60)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            ),
            child: Row(
              children: [
                ReorderableDragStartListener(
                  index: widget.dragIndex,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.grab,
                      child: CoverArt(
                        path: widget.coverPath,
                        size: 40,
                        borderRadius: 4,
                        iconSize: 16,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      HoverLinkText(
                        text: item.title,
                        onTap: widget.onOpenAlbum,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.zinc200,
                        ),
                      ),
                      const SizedBox(height: 1),
                      HoverLinkText(
                        text: item.artist.isNotEmpty
                            ? item.artist
                            : t('Unknown Artist'),
                        onTap: item.artist.isNotEmpty &&
                                widget.onOpenArtist != null
                            ? () => widget.onOpenArtist!(item.artist)
                            : null,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ],
                  ),
                ),
                if (item.queued)
                  Container(
                    margin: const EdgeInsets.only(right: 4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.zinc900,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppTheme.zinc800),
                    ),
                    child: const Text(
                      'Q',
                      style: TextStyle(
                        fontSize: 10,
                        color: AppTheme.accent400,
                      ),
                    ),
                  ),
                AnimatedOpacity(
                  opacity: _hovered ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 120),
                  child: IgnorePointer(
                    ignoring: !_hovered,
                    child: IconButton(
                      tooltip: t('Remove from queue'),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 26,
                        minHeight: 26,
                      ),
                      icon: const Icon(
                        AppIcons.close,
                        size: 16,
                        color: AppTheme.zinc400,
                      ),
                      onPressed: widget.onRemove,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
