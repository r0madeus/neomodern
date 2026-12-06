import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Displays imported cloud/missing tracks (from Spotify, YouTube Music, or M3U)
/// inside a playlist (`playlistId != null`) or Favorites (`playlistId == null`).
///
/// Tapping a pending row searches online, starts streaming immediately, and
/// queues a download so the track automatically converts into a permanent local
/// library item. Also provides a one-click "Download missing (N)" bulk action.
class PendingTracksSection extends StatefulWidget {
  const PendingTracksSection({
    super.key,
    required this.controller,
    this.playlistId,
    this.padding = const EdgeInsets.fromLTRB(16, 16, 16, 8),
  });

  final PlayerController controller;
  final PlatformInt64? playlistId;
  final EdgeInsetsGeometry padding;

  @override
  State<PendingTracksSection> createState() => _PendingTracksSectionState();
}

class _PendingTracksSectionState extends State<PendingTracksSection> {
  List<UiPendingTrack> _items = const [];
  bool _loaded = false;
  int _seenLibraryRevision = 0;

  final Set<int> _busyIds = <int>{};
  bool _bulkRunning = false;
  bool _bulkCancelled = false;
  int _bulkDone = 0;
  int _bulkTotal = 0;

  @override
  void initState() {
    super.initState();
    _seenLibraryRevision = widget.controller.libraryRevision;
    widget.controller.addListener(_onControllerChanged);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant PendingTracksSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _seenLibraryRevision = widget.controller.libraryRevision;
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.playlistId != widget.playlistId) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _bulkCancelled = true;
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    final rev = widget.controller.libraryRevision;
    if (rev == _seenLibraryRevision) return;
    _seenLibraryRevision = rev;
    unawaited(_load());
  }

  Future<void> _load() async {
    if (!widget.controller.initialized) {
      if (mounted) setState(() => _loaded = true);
      return;
    }
    try {
      final rows = await pendingTracksList(playlistId: widget.playlistId);
      if (!mounted) return;
      setState(() {
        _items = rows;
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  String _searchQuery(UiPendingTrack item) {
    final a = item.artist.trim();
    final t = item.title.trim();
    if (a.isEmpty) return t;
    return '$a $t';
  }

  /// Picks the best online match by duration closeness (when known) and title
  /// match, avoiding obvious live/cover mismatches when an exact duration match
  /// is available.
  UiOnlineTrack? _pickBestOnlineMatch(
    UiPendingTrack pending,
    List<UiOnlineTrack> candidates,
  ) {
    if (candidates.isEmpty) return null;
    final targetSecs =
        pending.durationMs != null ? (pending.durationMs!.toInt() / 1000.0) : null;
    final wantedTitle = pending.title.toLowerCase();

    UiOnlineTrack best = candidates.first;
    double bestScore = -1e9;
    for (final c in candidates.take(8)) {
      var score = 0.0;
      final cTitle = c.title.toLowerCase();
      if (cTitle == wantedTitle) {
        score += 30;
      } else if (cTitle.contains(wantedTitle) || wantedTitle.contains(cTitle)) {
        score += 15;
      }
      if (targetSecs != null &&
          c.durationSeconds != null &&
          c.durationSeconds! > 0) {
        final diff = (c.durationSeconds! - targetSecs).abs();
        if (diff <= 5) {
          score += 40;
        } else if (diff <= 15) {
          score += 20;
        } else if (diff > 45) {
          score -= 25;
        }
      }
      if (!wantedTitle.contains('live') && cTitle.contains('live')) {
        score -= 12;
      }
      if (!wantedTitle.contains('cover') && cTitle.contains('cover')) {
        score -= 15;
      }
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    return best;
  }

  Future<void> _playAndDownload(UiPendingTrack item) async {
    final id = item.id.toInt();
    if (_busyIds.contains(id)) return;
    setState(() => _busyIds.add(id));
    try {
      final result = await widget.controller.searchOnline(_searchQuery(item));
      if (!mounted) return;
      final best = _pickBestOnlineMatch(item, result.tracks);
      if (best == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('No online match found for "{title}"', {'title': item.title}),
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      await widget.controller.playOnlineTracks([best]);
      unawaited(widget.controller.downloadOnlineTrack(best));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Playing & downloading "{title}"...', {'title': best.title}),
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<void> _downloadOnly(UiPendingTrack item) async {
    final id = item.id.toInt();
    if (_busyIds.contains(id)) return;
    setState(() => _busyIds.add(id));
    try {
      final result = await widget.controller.searchOnline(_searchQuery(item));
      if (!mounted) return;
      final best = _pickBestOnlineMatch(item, result.tracks);
      if (best == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('No online match found for "{title}"', {'title': item.title}),
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      await widget.controller.downloadOnlineTrack(best);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Queued download for "{title}"', {'title': best.title}),
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$e'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _busyIds.remove(id));
    }
  }

  Future<void> _downloadAllMissing() async {
    if (_bulkRunning || _items.isEmpty) return;
    final queue = List<UiPendingTrack>.from(_items);
    setState(() {
      _bulkRunning = true;
      _bulkCancelled = false;
      _bulkDone = 0;
      _bulkTotal = queue.length;
    });

    var queuedCount = 0;
    for (var i = 0; i < queue.length; i++) {
      if (!mounted || _bulkCancelled) break;
      final item = queue[i];
      final id = item.id.toInt();
      if (mounted) setState(() => _busyIds.add(id));
      try {
        final result = await widget.controller.searchOnline(_searchQuery(item));
        final best = _pickBestOnlineMatch(item, result.tracks);
        if (best != null) {
          final job = await widget.controller.downloadOnlineTrack(best);
          if (job != null) queuedCount++;
        }
      } catch (_) {}
      if (mounted) {
        setState(() {
          _busyIds.remove(id);
          _bulkDone = i + 1;
        });
      }
      if (i + 1 < queue.length && !_bulkCancelled) {
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    }

    if (!mounted) return;
    setState(() => _bulkRunning = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          t('Queued {n} missing tracks for download', {'n': queuedCount}),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _remove(UiPendingTrack item) async {
    try {
      await pendingTrackRemove(pendingId: item.id);
      if (!mounted) return;
      setState(() => _items = _items.where((x) => x.id != item.id).toList());
    } catch (_) {}
  }

  String _formatDuration(PlatformInt64? ms) {
    if (ms == null || ms.toInt() <= 0) return '';
    final totalSecs = ms.toInt() ~/ 1000;
    final mins = totalSecs ~/ 60;
    final secs = totalSecs % 60;
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded || _items.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.zinc900.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.hairline),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 10,
              runSpacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.cloud_download_outlined,
                      size: 17,
                      color: AppTheme.accent400,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      t('Not downloaded yet ({n})', {'n': _items.length}),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ],
                ),
                if (_bulkRunning)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '$_bulkDone / $_bulkTotal',
                        style: AppTheme.monoStyle(
                          fontSize: 12,
                          color: AppTheme.zinc300,
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () => setState(() => _bulkCancelled = true),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(t('Cancel')),
                      ),
                    ],
                  )
                else
                  FilledButton.icon(
                    onPressed: _downloadAllMissing,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(AppIcons.download, size: 15),
                    label: Text(
                      t('Download missing ({n})', {'n': _items.length}),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          for (final item in _items) _buildRow(item),
        ],
      ),
    );
  }

  Widget _buildRow(UiPendingTrack item) {
    final busy = _busyIds.contains(item.id.toInt());
    final dur = _formatDuration(item.durationMs);
    final subtitleParts = [
      if (item.artist.isNotEmpty) item.artist,
      if (item.album.isNotEmpty) item.album,
    ];

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        onTap: busy ? null : () => _playAndDownload(item),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppTheme.zinc800.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                ),
                alignment: Alignment.center,
                child: busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(
                        Icons.cloud_outlined,
                        size: 18,
                        color: AppTheme.zinc400,
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.zinc200,
                      ),
                    ),
                    if (subtitleParts.isNotEmpty)
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc500,
                        ),
                      ),
                  ],
                ),
              ),
              if (dur.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  dur,
                  style: AppTheme.monoStyle(
                    fontSize: 11.5,
                    color: AppTheme.zinc500,
                  ),
                ),
              ],
              const SizedBox(width: 4),
              IconButton(
                tooltip: t('Download'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  AppIcons.download,
                  size: 17,
                  color: AppTheme.zinc400,
                ),
                onPressed: busy ? null : () => _downloadOnly(item),
              ),
              IconButton(
                tooltip: t('Remove'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  AppIcons.close,
                  size: 16,
                  color: AppTheme.zinc500,
                ),
                onPressed: busy ? null : () => _remove(item),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
