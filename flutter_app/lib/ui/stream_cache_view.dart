import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens the Offline Stream Cache manager (full screen on mobile, dialog on desktop).
Future<void> showStreamCacheView({
  required BuildContext context,
  required PlayerController controller,
}) {
  final narrow = MediaQuery.sizeOf(context).width < 720;
  if (narrow) {
    return Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          backgroundColor: AppTheme.zinc950,
          appBar: AppBar(
            backgroundColor: AppTheme.zinc950,
            surfaceTintColor: Colors.transparent,
            title: Text(t('Offline stream cache')),
          ),
          body: _StreamCacheBody(controller: controller),
        ),
      ),
    );
  }
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: BorderSide(color: AppTheme.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  const Icon(AppIcons.download, size: 18, color: AppTheme.accent500),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      t('Offline stream cache'),
                      style: AppTheme.displayStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(AppIcons.close, size: 18, color: AppTheme.zinc400),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: AppTheme.hairline),
            Expanded(child: _StreamCacheBody(controller: controller)),
          ],
        ),
      ),
    ),
  );
}

class _StreamCacheBody extends StatefulWidget {
  const _StreamCacheBody({required this.controller});

  final PlayerController controller;

  @override
  State<_StreamCacheBody> createState() => _StreamCacheBodyState();
}

class _StreamCacheBodyState extends State<_StreamCacheBody> {
  UiStreamCacheStatus? _status;
  bool _loading = true;
  bool _busy = false;
  String? _message;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final s = await streamCacheStatus();
      if (!mounted) return;
      setState(() {
        _status = s;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _updateSettings({
    bool? enabled,
    int? maxMb,
    bool? autoSave,
  }) async {
    final s = _status;
    if (s == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await streamCacheSetSettings(
        enabled: enabled ?? s.enabled,
        maxMb: BigInt.from(maxMb ?? s.maxMb.toInt()),
        autoSaveToLibrary: autoSave ?? s.autoSaveToLibrary,
        saveFolder: s.saveFolder,
      );
      if (!mounted) return;
      setState(() {
        _status = updated;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  Future<void> _saveToLibrary(UiCachedStreamEntry entry) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = null;
    });
    try {
      final savedPath = await streamCacheSaveToLibrary(key: entry.key);
      await widget.controller.notifyLibraryChanged();
      await _load();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = t('Saved to library: {path}', {'path': savedPath});
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  Future<void> _playOffline(UiCachedStreamEntry entry) async {
    try {
      await streamCachePlay(key: entry.key);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _remove(UiCachedStreamEntry entry) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final updated = await streamCacheRemove(key: entry.key);
      if (!mounted) return;
      setState(() {
        _status = updated;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  Future<void> _clearAll() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = null;
    });
    try {
      final updated = await streamCacheClear();
      if (!mounted) return;
      setState(() {
        _status = updated;
        _busy = false;
        _message = t('Stream cache cleared');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _status == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final s = _status;
    if (s == null) {
      return Center(
        child: Text(
          _error ?? t('Unavailable'),
          style: const TextStyle(color: AppTheme.zinc400),
        ),
      );
    }

    final maxMb = s.maxMb.toInt();
    final totalBytes = s.totalBytes.toInt();
    final maxBytes = maxMb * 1024 * 1024;
    final usageRatio = maxBytes > 0 ? (totalBytes / maxBytes).clamp(0.0, 1.0) : 0.0;

    return ListView(
      padding: const EdgeInsets.all(18),
      children: [
        if (_error != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: AppTheme.danger.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.danger.withValues(alpha: 0.35)),
            ),
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 12.5, color: AppTheme.danger),
            ),
          ),
        ],
        if (_message != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: AppTheme.accent500.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.accent500.withValues(alpha: 0.35)),
            ),
            child: Text(
              _message!,
              style: const TextStyle(fontSize: 12.5, color: AppTheme.accent500),
            ),
          ),
        ],
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppTheme.zinc800,
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
            border: Border.all(color: AppTheme.hairline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  t('Cache streamed tracks for offline playback'),
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc100,
                  ),
                ),
                subtitle: Text(
                  t('Automatically keeps played remote streams in a size-limited LRU cache'),
                  style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
                ),
                value: s.enabled,
                onChanged: _busy ? null : (v) => _updateSettings(enabled: v),
              ),
              Divider(height: 16, color: AppTheme.hairline),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('Cache size limit'),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ),
                  Text(
                    '${_formatBytes(totalBytes)} / ${_formatMb(maxMb)}',
                    style: AppTheme.monoStyle(
                      fontSize: 12,
                      color: AppTheme.accent500,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: usageRatio,
                  minHeight: 6,
                  backgroundColor: AppTheme.zinc950,
                  color: AppTheme.accent500,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final presetMb in const [256, 512, 1024, 2048, 5120])
                    ChoiceChip(
                      label: Text(_formatMb(presetMb)),
                      selected: maxMb == presetMb,
                      onSelected: _busy
                          ? null
                          : (_) => _updateSettings(maxMb: presetMb),
                    ),
                ],
              ),
              Divider(height: 20, color: AppTheme.hairline),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  t('Auto-save played streams to library'),
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: AppTheme.zinc100,
                  ),
                ),
                subtitle: Text(
                  t('Copies every cached stream permanently into your library folder (off by default)'),
                  style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
                ),
                value: s.autoSaveToLibrary,
                onChanged: _busy ? null : (v) => _updateSettings(autoSave: v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: Text(
                '${t('Cached tracks')} (${s.entryCount})',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.zinc100,
                ),
              ),
            ),
            if (s.entries.isNotEmpty)
              OutlinedButton.icon(
                onPressed: _busy ? null : _clearAll,
                icon: const Icon(AppIcons.delete, size: 15),
                label: Text(t('Clear cache')),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (s.entries.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppTheme.zinc800,
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.hairline),
            ),
            child: Text(
              t('No cached streams yet. Tracks played from external sources will appear here.'),
              style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
            ),
          )
        else
          for (final entry in s.entries)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.zinc800,
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                border: Border.all(color: AppTheme.hairline),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: t('Play offline'),
                    icon: const Icon(AppIcons.play, size: 16, color: AppTheme.accent500),
                    onPressed: () => _playOffline(entry),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.title.isNotEmpty ? entry.title : entry.externalId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.zinc100,
                          ),
                        ),
                        Text(
                          [
                            if (entry.artist.isNotEmpty) entry.artist,
                            entry.source,
                            _formatBytes(entry.sizeBytes.toInt()),
                            if (entry.savedPath != null) t('Saved'),
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (entry.savedPath == null)
                    IconButton(
                      tooltip: t('Save to library'),
                      icon: const Icon(AppIcons.download, size: 16, color: AppTheme.zinc100),
                      onPressed: _busy ? null : () => _saveToLibrary(entry),
                    ),
                  IconButton(
                    tooltip: t('Remove from cache'),
                    icon: const Icon(AppIcons.delete, size: 16, color: AppTheme.danger),
                    onPressed: _busy ? null : () => _remove(entry),
                  ),
                ],
              ),
            ),
      ],
    );
  }

  String _formatMb(int mb) {
    if (mb >= 1024 && mb % 1024 == 0) {
      return '${mb ~/ 1024} GB';
    }
    return '$mb MB';
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var v = bytes.toDouble();
    var idx = 0;
    while (v >= 1024 && idx < units.length - 1) {
      v /= 1024;
      idx++;
    }
    return '${v.toStringAsFixed(idx == 0 ? 0 : 1)} ${units[idx]}';
  }
}
