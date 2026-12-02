import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/track_menu.dart';
import 'package:neomodern/ui/widgets/format_badge.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';

/// Filesystem folder browser over the scanned library, built for users with
/// folder-organized or untagged archives. Works on both desktop and mobile.
class FoldersView extends StatefulWidget {
  const FoldersView({
    super.key,
    required this.controller,
    this.onOpenArtist,
    this.onOpenAlbum,
    this.compact = false,
  });

  final PlayerController controller;
  final void Function(String artist)? onOpenArtist;
  final void Function(PlatformInt64 albumId)? onOpenAlbum;
  final bool compact;

  @override
  State<FoldersView> createState() => _FoldersViewState();
}

class _FoldersViewState extends State<FoldersView> {
  UiFolderBrowsePage? _page;
  String? _currentPath;
  bool _loading = true;
  String? _error;
  int _seenLibraryRevision = 0;

  @override
  void initState() {
    super.initState();
    _seenLibraryRevision = widget.controller.libraryRevision;
    widget.controller.addListener(_onControllerChanged);
    unawaited(_load(null));
  }

  void _onControllerChanged() {
    final rev = widget.controller.libraryRevision;
    if (rev == _seenLibraryRevision) return;
    _seenLibraryRevision = rev;
    unawaited(_load(_currentPath));
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  Future<void> _load(String? path) async {
    setState(() {
      _loading = true;
      _error = null;
      _currentPath = path;
    });
    final page = await widget.controller.browseFolder(path);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _page = page;
      if (page == null) {
        _error = widget.controller.lastError ?? t('Could not load folder.');
      }
    });
  }

  Future<void> _playFolderTracks({int startIndex = 0, bool shuffle = false}) async {
    final tracks = _page?.tracks;
    if (tracks == null || tracks.isEmpty) return;
    final paths = tracks.map((e) => e.path).toList();
    final ctx = _currentPath == null
        ? t('Folders')
        : _displayFolderName(_currentPath!);
    if (shuffle) {
      await widget.controller.playTracksShuffled(paths, context: ctx);
    } else {
      await widget.controller.playTracks(paths, startIndex, context: ctx);
    }
  }

  String _displayFolderName(String path) {
    final clean = path.replaceAll(RegExp(r'[/\\]+$'), '');
    final parts = clean.split(RegExp(r'[/\\]')).where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? path : parts.last;
  }

  String _formatDuration(BigInt? ms) {
    if (ms == null) return '';
    final totalSecs = ms.toInt() ~/ 1000;
    final m = totalSecs ~/ 60;
    final s = totalSecs % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final folders = page?.folders ?? const <UiFolderBrowseEntry>[];
    final tracks = page?.tracks ?? const <UiTrackRow>[];
    final inSubfolder = page?.currentPath != null;
    final title = inSubfolder
        ? _displayFolderName(page!.currentPath!)
        : t('Folders');

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final currentTrackPath = ctrl.snapshot.current?.path;
        final isPlaying = ctrl.snapshot.status == 'playing';

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                widget.compact ? 16 : 28,
                widget.compact ? 12 : 24,
                widget.compact ? 16 : 28,
                12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (inSubfolder) ...[
                        IconButton(
                          tooltip: t('Up one folder'),
                          onPressed: () => _load(page?.parentPath),
                          icon: const Icon(AppIcons.back, size: 20),
                        ),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.displayStyle(
                            fontSize: widget.compact ? 22 : 28,
                            color: AppTheme.zinc100,
                          ),
                        ),
                      ),
                      if (tracks.isNotEmpty) ...[
                        FilledButton.icon(
                          onPressed: () => _playFolderTracks(startIndex: 0),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppTheme.accent500,
                            foregroundColor: AppTheme.zinc950,
                          ),
                          icon: const Icon(AppIcons.play, size: 16),
                          label: Text(
                            t('Play'),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (widget.compact)
                          IconButton(
                            tooltip: t('Shuffle'),
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(
                              AppIcons.shuffle,
                              size: 18,
                              color: AppTheme.zinc200,
                            ),
                            onPressed: () => _playFolderTracks(shuffle: true),
                          )
                        else
                          OutlinedButton.icon(
                            onPressed: () => _playFolderTracks(shuffle: true),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppTheme.zinc100,
                              side: const BorderSide(color: AppTheme.zinc800),
                            ),
                            icon: const Icon(AppIcons.shuffle, size: 16),
                            label: Text(t('Shuffle')),
                          ),
                      ],
                    ],
                  ),
                  if (inSubfolder && !widget.compact) ...[
                    const SizedBox(height: 4),
                    Text(
                      page!.currentPath!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.monoStyle(
                        fontSize: 11.5,
                        color: AppTheme.zinc500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1, color: AppTheme.zinc800),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Text(
                            _error!,
                            style: const TextStyle(color: AppTheme.danger),
                          ),
                        )
                      : (folders.isEmpty && tracks.isEmpty)
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  t('No folders or tracks found here.'),
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              ),
                            )
                          : ListView.builder(
                              padding: EdgeInsets.fromLTRB(
                                widget.compact ? 8 : 20,
                                8,
                                widget.compact ? 8 : 20,
                                widget.compact ? 120 : 28,
                              ),
                              itemCount: folders.length + tracks.length,
                              itemBuilder: (context, index) {
                                if (index < folders.length) {
                                  final folder = folders[index];
                                  final subCount = folder.subfolderCount.toInt();
                                  final trackCount = folder.trackCount.toInt();
                                  final subtitleParts = <String>[
                                    t('{n} tracks', {'n': trackCount.toString()}),
                                    if (subCount > 0)
                                      t('{n} folders', {'n': subCount.toString()}),
                                  ];
                                  return ListTile(
                                    leading: Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: AppTheme.zinc800,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Icon(
                                        AppIcons.folder,
                                        size: 20,
                                        color: AppTheme.accent400,
                                      ),
                                    ),
                                    title: Text(
                                      folder.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                        color: AppTheme.zinc100,
                                      ),
                                    ),
                                    subtitle: Text(
                                      subtitleParts.join(' · '),
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: AppTheme.zinc400,
                                      ),
                                    ),
                                    trailing: const Icon(
                                      AppIcons.arrowForward,
                                      size: 16,
                                      color: AppTheme.zinc500,
                                    ),
                                    onTap: () => _load(folder.path),
                                  );
                                }

                                final tIndex = index - folders.length;
                                final track = tracks[tIndex];
                                final isCurrent = currentTrackPath == track.path;
                                return ListTile(
                                  leading: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      CoverArt(
                                        path: track.cover,
                                        size: 40,
                                        borderRadius: 4,
                                        iconSize: 18,
                                      ),
                                      if (isCurrent)
                                        Container(
                                          width: 40,
                                          height: 40,
                                          decoration: BoxDecoration(
                                            color: Colors.black54,
                                            borderRadius: BorderRadius.circular(4),
                                          ),
                                          child: Center(
                                            child: EqualizerIndicator(
                                              playing: isPlaying,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  title: Text(
                                    track.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: isCurrent
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: isCurrent
                                          ? AppTheme.accent400
                                          : AppTheme.zinc100,
                                    ),
                                  ),
                                  subtitle: Row(
                                    children: [
                                      if (ctrl.showFormatBadges) ...[
                                        AudioFormatBadge(path: track.path),
                                        const SizedBox(width: 6),
                                      ],
                                      Expanded(
                                        child: Text(
                                          track.artist.isNotEmpty
                                              ? track.artist
                                              : t('Unknown artist'),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: AppTheme.zinc400,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _formatDuration(track.durationMs),
                                        style: AppTheme.monoStyle(
                                          fontSize: 11.5,
                                          color: AppTheme.zinc500,
                                        ),
                                      ),
                                      TrackMoreButton(
                                        track: track,
                                        controller: ctrl,
                                        onPlay: () =>
                                            _playFolderTracks(startIndex: tIndex),
                                        onOpenArtist: widget.onOpenArtist,
                                        onOpenAlbum: widget.onOpenAlbum,
                                      ),
                                    ],
                                  ),
                                  onTap: () =>
                                      _playFolderTracks(startIndex: tIndex),
                                );
                              },
                            ),
            ),
          ],
        );
      },
    );
  }
}
