import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';

/// Dynamic playlist view over locally cached offline stream tracks (similar to
/// Spotify's Downloaded / Offline playlist). Works on desktop and mobile.
class OfflineCachePlaylistView extends StatefulWidget {
  const OfflineCachePlaylistView({
    super.key,
    required this.controller,
    this.compact = false,
  });

  final PlayerController controller;
  final bool compact;

  @override
  State<OfflineCachePlaylistView> createState() =>
      _OfflineCachePlaylistViewState();
}

class _OfflineCachePlaylistViewState extends State<OfflineCachePlaylistView> {
  UiStreamCacheStatus? _status;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _lastTrackPath;
  Timer? _autoRefreshTimer;
  final Set<String> _savedKeys = <String>{};

  @override
  void initState() {
    super.initState();
    _lastTrackPath = widget.controller.snapshot.current?.path;
    widget.controller.addListener(_onControllerChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _autoRefreshTimer?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    final path = widget.controller.snapshot.current?.path;
    if (path != _lastTrackPath) {
      _lastTrackPath = path;
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) unawaited(_load(silent: true));
      });
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final st = await streamCacheStatus();
      if (!mounted) return;
      setState(() {
        _status = st;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (!silent) _error = e.toString();
      });
    }
  }

  Future<void> _saveToLibrary(UiCachedStreamEntry entry) async {
    if (_savedKeys.contains(entry.key)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t('Already on device')),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await streamCacheSaveToLibrary(key: entry.key);
      if (mounted) {
        setState(() => _savedKeys.add(entry.key));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('Downloaded "{title}" to device', {'title': entry.title}),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(UiCachedStreamEntry entry) async {
    setState(() => _busy = true);
    try {
      final st = await streamCacheRemove(key: entry.key);
      if (!mounted) return;
      setState(() => _status = st);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _formatSize(BigInt bytes) {
    final b = bytes.toInt();
    if (b < 1024) return '$b B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final entries = _status?.entries ?? const <UiCachedStreamEntry>[];
    final totalBytes = _status?.totalBytes ?? BigInt.zero;

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final currentTitle = ctrl.snapshot.current?.title;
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
                      const Icon(
                        AppIcons.cloud,
                        size: 22,
                        color: AppTheme.accent400,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          t('Offline'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.displayStyle(
                            fontSize: widget.compact ? 22 : 28,
                            color: AppTheme.zinc100,
                          ),
                        ),
                      ),
                      if (entries.isNotEmpty) ...[
                        FilledButton.icon(
                          onPressed: () => ctrl.playOfflineCache(startIndex: 0),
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
                        OutlinedButton.icon(
                          onPressed: () =>
                              ctrl.playOfflineCache(startIndex: 0, shuffle: true),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.zinc100,
                            side: const BorderSide(color: AppTheme.zinc800),
                          ),
                          icon: const Icon(AppIcons.shuffle, size: 16),
                          label: Text(t('Shuffle')),
                        ),
                      ],
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: t('Refresh'),
                        onPressed: _loading ? null : _load,
                        icon: const Icon(AppIcons.refresh, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    entries.isEmpty
                        ? t(
                            'Streamed tracks are cached here automatically for offline playback.',
                          )
                        : '${t('{n} tracks', {'n': entries.length.toString()})} · ${_formatSize(totalBytes)} · ${t('Automatic cache — tap download to keep permanently')}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.zinc400,
                    ),
                  ),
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
                      : entries.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  t('No offline cached tracks yet.'),
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              ),
                            )
                          : ListView.separated(
                              padding: EdgeInsets.fromLTRB(
                                widget.compact ? 8 : 20,
                                8,
                                widget.compact ? 8 : 20,
                                widget.compact ? 120 : 28,
                              ),
                              itemCount: entries.length,
                              separatorBuilder: (_, _) => const Divider(
                                height: 1,
                                color: AppTheme.zinc800,
                              ),
                              itemBuilder: (context, index) {
                                final e = entries[index];
                                final isCurrent = currentTitle == e.title &&
                                    ctrl.snapshot.context == 'offline-cache';
                                final sub = [
                                  if (e.artist.isNotEmpty) e.artist,
                                  _formatSize(e.sizeBytes),
                                ].join(' · ');
                                return ListTile(
                                  leading: Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: AppTheme.zinc800,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Center(
                                      child: isCurrent
                                          ? EqualizerIndicator(
                                              playing: isPlaying,
                                            )
                                          : const Icon(
                                              AppIcons.songs,
                                              size: 18,
                                              color: AppTheme.accent400,
                                            ),
                                    ),
                                  ),
                                  title: Text(
                                    e.title.isNotEmpty ? e.title : e.externalId,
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
                                  subtitle: Text(
                                    sub,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.zinc400,
                                    ),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: _savedKeys.contains(e.key)
                                            ? t('On device')
                                            : t('Keep permanently'),
                                        onPressed: _busy
                                            ? null
                                            : () => _saveToLibrary(e),
                                        icon: Icon(
                                          _savedKeys.contains(e.key)
                                              ? AppIcons.saveChecked
                                              : AppIcons.download,
                                          size: 17,
                                          color: _savedKeys.contains(e.key)
                                              ? AppTheme.accent400
                                              : AppTheme.zinc300,
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: t('Remove'),
                                        onPressed:
                                            _busy ? null : () => _remove(e),
                                        icon: const Icon(
                                          AppIcons.delete,
                                          size: 17,
                                          color: AppTheme.zinc400,
                                        ),
                                      ),
                                    ],
                                  ),
                                  onTap: () =>
                                      ctrl.playOfflineCache(startIndex: index),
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
