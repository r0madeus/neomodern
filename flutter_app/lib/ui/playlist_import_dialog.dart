import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/state/playlist_zip_reader.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens the playlist importer supporting single M3U/CSV files, Exportify /
/// Google Takeout `.zip` archives, and direct YouTube Music / Spotify / Deezer
/// playlist URLs.
Future<UiPlaylistInfo?> showPlaylistImportDialog({
  required BuildContext context,
  required PlayerController controller,
}) async {
  return showDialog<UiPlaylistInfo>(
    context: context,
    builder: (ctx) => _PlaylistImportSourceDialog(controller: controller),
  );
}

class _PlaylistImportPreviewDialog extends StatefulWidget {
  const _PlaylistImportPreviewDialog({
    required this.controller,
    required this.preview,
  });

  final PlayerController controller;
  final UiPlaylistImportPreview preview;

  @override
  State<_PlaylistImportPreviewDialog> createState() =>
      _PlaylistImportPreviewDialogState();
}

class _PlaylistImportPreviewDialogState
    extends State<_PlaylistImportPreviewDialog> {
  late final TextEditingController _nameCtrl;
  bool _importToFavorites = false;
  bool _keepMissing = true;
  bool _showUnmatched = false;
  bool _importing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.preview.suggestedName);
    final lowerName = widget.preview.suggestedName.toLowerCase();
    if (lowerName.contains('liked') ||
        lowerName.contains('favorite') ||
        lowerName.contains('beğeni')) {
      _importToFavorites = true;
    }
    if (widget.preview.matchedCount == 0 && widget.preview.unmatchedCount > 0) {
      _showUnmatched = true;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  int get _effectiveImportCount {
    final matched = widget.preview.matchedTrackIds.length;
    final pending = _keepMissing ? widget.preview.unmatchedEntries.length : 0;
    return matched + pending;
  }

  Future<void> _commit() async {
    final pending = _keepMissing
        ? widget.preview.unmatchedEntries
        : const <UiPendingTrackInput>[];
    if (widget.preview.matchedTrackIds.isEmpty && pending.isEmpty) return;

    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      if (_importToFavorites) {
        final res = await favoritesCommitImportWithPending(
          trackIds: widget.preview.matchedTrackIds,
          pending: pending,
        );
        await widget.controller.refreshFavorites();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('Imported {matched} local + {pending} cloud tracks to Favorites', {
                'matched': '${res.matchedAdded}',
                'pending': '${res.pendingAdded}',
              }),
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
        Navigator.of(context).pop(null);
      } else {
        final name = _nameCtrl.text.trim();
        if (name.isEmpty) return;
        final created = await playlistsCommitImportWithPending(
          name: name,
          trackIds: widget.preview.matchedTrackIds,
          pending: pending,
        );
        await widget.controller.refreshPlaylists();
        if (!mounted) return;
        Navigator.of(context).pop(created);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.preview;
    final hasAnyToImport = _effectiveImportCount > 0;
    final canImport = !_importing &&
        hasAnyToImport &&
        (_importToFavorites || _nameCtrl.text.trim().isNotEmpty);

    return AlertDialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: BorderSide(color: AppTheme.hairline),
      ),
      title: Row(
        children: [
          Icon(AppIcons.queue, size: 18, color: AppTheme.accent500),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t('Import playlist'),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc100,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppTheme.accent500.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            ),
            child: Text(
              p.detectedFormat,
              style: AppTheme.monoStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.accent500,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: Text(t('New playlist')),
                  selected: !_importToFavorites,
                  onSelected: (_) => setState(() => _importToFavorites = false),
                ),
                ChoiceChip(
                  label: Text(t('Favorites')),
                  selected: _importToFavorites,
                  onSelected: (_) => setState(() => _importToFavorites = true),
                ),
              ],
            ),
            if (!_importToFavorites) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _nameCtrl,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: t('Playlist name'),
                  isDense: true,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppTheme.zinc800,
                borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                border: Border.all(color: AppTheme.hairline),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      t(
                        '{matched} of {total} tracks matched in your library',
                        {
                          'matched': '${p.matchedCount}',
                          'total': '${p.totalEntries}',
                        },
                      ),
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ),
                  if (p.unmatchedCount > 0)
                    Text(
                      t('{n} missing', {'n': '${p.unmatchedCount}'}),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.zinc400,
                      ),
                    ),
                ],
              ),
            ),
            if (p.unmatchedCount > 0) ...[
              const SizedBox(height: 6),
              CheckboxListTile(
                value: _keepMissing,
                onChanged: (v) => setState(() => _keepMissing = v ?? true),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(
                  t('Keep missing tracks to stream & download on tap'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.zinc200,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                ChoiceChip(
                  label: Text('${t('Matched')} (${p.matchedCount})'),
                  selected: !_showUnmatched,
                  onSelected: (_) => setState(() => _showUnmatched = false),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text('${t('Unmatched')} (${p.unmatchedCount})'),
                  selected: _showUnmatched,
                  onSelected: (_) => setState(() => _showUnmatched = true),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: Container(
                decoration: BoxDecoration(
                  color: AppTheme.zinc950,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  border: Border.all(color: AppTheme.hairline),
                ),
                child: _showUnmatched
                    ? (p.unmatchedSamples.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                t('Every track was matched!'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: p.unmatchedSamples.length,
                            separatorBuilder: (_, _) =>
                                Divider(height: 1, color: AppTheme.hairline),
                            itemBuilder: (_, i) => Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              child: Text(
                                p.unmatchedSamples[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ),
                          ))
                    : (p.matchedPreview.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                t('No matching tracks found in your local library.'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: p.matchedPreview.length,
                            separatorBuilder: (_, _) =>
                                Divider(height: 1, color: AppTheme.hairline),
                            itemBuilder: (_, i) {
                              final row = p.matchedPreview[i];
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      row.matchedTitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppTheme.zinc100,
                                      ),
                                    ),
                                    Text(
                                      row.matchedArtist,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: AppTheme.zinc400,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          )),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _importing ? null : () => Navigator.of(context).pop(),
          child: Text(t('Cancel')),
        ),
        FilledButton(
          onPressed: canImport ? _commit : null,
          child: _importing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  t('Import {n} tracks', {'n': '$_effectiveImportCount'}),
                ),
        ),
      ],
    );
  }
}

class _PlaylistImportSourceDialog extends StatefulWidget {
  const _PlaylistImportSourceDialog({required this.controller});

  final PlayerController controller;

  @override
  State<_PlaylistImportSourceDialog> createState() =>
      _PlaylistImportSourceDialogState();
}

class _PlaylistImportSourceDialogState
    extends State<_PlaylistImportSourceDialog> {
  bool _pasteLinkMode = false;
  bool _busy = false;
  String? _error;
  final TextEditingController _urlCtrl = TextEditingController();

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final files = await FilePicker.pickFiles(
        dialogTitle: t('Import playlist (M3U / CSV / ZIP)'),
        type: Platform.isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: Platform.isAndroid
            ? null
            : const ['m3u', 'm3u8', 'csv', 'zip'],
      );
      if (!mounted) return;
      if (files.isEmpty) {
        setState(() => _busy = false);
        return;
      }
      final file = files.first;
      final isZip = file.name.toLowerCase().endsWith('.zip') ||
          (file.path?.toLowerCase().endsWith('.zip') ?? false);

      if (isZip) {
        const maxZipBytes = 64 * 1024 * 1024;
        final path = file.path;
        if (path != null && path.isNotEmpty) {
          if (await File(path).length() > maxZipBytes) {
            throw Exception(t('ZIP archive is too large to import.'));
          }
        }
        final Uint8List bytes = (path != null && path.isNotEmpty)
            ? await File(path).readAsBytes()
            : await file.readAsBytes();
        if (bytes.length > maxZipBytes) {
          throw Exception(t('ZIP archive is too large to import.'));
        }
        final entries = extractPlaylistFilesFromZip(bytes);
        if (entries.isEmpty) {
          throw Exception(t('No CSV or M3U playlists found inside this ZIP.'));
        }
        final items = <_BulkZipEntry>[];
        for (final entry in entries) {
          try {
            final preview = await playlistsPreviewImportText(
              filename: entry.name,
              content: entry.content,
            );
            if (preview.totalEntries == 0) continue;
            items.add(
              _BulkZipEntry(
                filename: entry.name,
                preview: preview,
                importToFavorites: isFavoritesPlaylistName(entry.name) ||
                    isFavoritesPlaylistName(preview.suggestedName),
              ),
            );
          } catch (_) {
            // Skip malformed or unrelated CSV files in Takeout archives.
          }
        }
        if (items.isEmpty) {
          throw Exception(t('No CSV or M3U playlists found inside this ZIP.'));
        }
        if (!mounted) return;
        final nav = Navigator.of(context);
        final created = await showDialog<UiPlaylistInfo>(
          context: context,
          builder: (ctx) => _BulkZipImportDialog(
            controller: widget.controller,
            entries: items,
          ),
        );
        if (mounted) nav.pop(created);
        return;
      }

      UiPlaylistImportPreview preview;
      final path = file.path;
      if (path != null && path.isNotEmpty) {
        preview = await playlistsPreviewImportFile(srcPath: path);
      } else {
        final bytes = await file.readAsBytes();
        final text = utf8.decode(bytes, allowMalformed: true);
        preview = await playlistsPreviewImportText(
          filename: file.name,
          content: text,
        );
      }
      if (!mounted) return;
      final nav = Navigator.of(context);
      final created = await showDialog<UiPlaylistInfo>(
        context: context,
        builder: (ctx) => _PlaylistImportPreviewDialog(
          controller: widget.controller,
          preview: preview,
        ),
      );
      if (mounted) nav.pop(created);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  Future<void> _fetchFromUrl() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) return;
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      setState(() {
        _error = t('Paste a valid http(s) playlist link.');
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.controller.searchOnline(url);
      if (result.tracks.isEmpty) {
        throw Exception(t('No tracks found at this link.'));
      }
      final title = result.albums.isNotEmpty &&
              result.albums.first.title.trim().isNotEmpty
          ? result.albums.first.title.trim()
          : 'Imported Playlist';
      final csv = onlineTracksToExportifyCsv(result.tracks);
      final preview = await playlistsPreviewImportText(
        filename: '$title.csv',
        content: csv,
      );
      if (!mounted) return;
      final nav = Navigator.of(context);
      final created = await showDialog<UiPlaylistInfo>(
        context: context,
        builder: (ctx) => _PlaylistImportPreviewDialog(
          controller: widget.controller,
          preview: preview,
        ),
      );
      if (mounted) nav.pop(created);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: BorderSide(color: AppTheme.hairline),
      ),
      title: Row(
        children: [
          Icon(AppIcons.queue, size: 18, color: AppTheme.accent500),
          const SizedBox(width: 8),
          Text(
            t('Import playlist'),
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppTheme.zinc100,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ChoiceChip(
                  label: Text(t('File / ZIP')),
                  selected: !_pasteLinkMode,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                            _pasteLinkMode = false;
                            _error = null;
                          }),
                ),
                ChoiceChip(
                  label: Text(t('Paste link')),
                  selected: _pasteLinkMode,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                            _pasteLinkMode = true;
                            _error = null;
                          }),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (!_pasteLinkMode) ...[
              Text(
                t(
                  'Choose an M3U/CSV playlist file, or an Exportify / Google Takeout .zip archive to import all playlists at once.',
                ),
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.zinc400,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _busy ? null : _pickFile,
                icon: _busy
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.folder, size: 16),
                label: Text(t('Choose file or .zip')),
              ),
            ] else ...[
              Text(
                t(
                  'Paste a public YouTube Music, YouTube, Spotify, or Deezer playlist link.',
                ),
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.zinc400,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _urlCtrl,
                enabled: !_busy,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _fetchFromUrl(),
                decoration: InputDecoration(
                  hintText: 'https://open.spotify.com/playlist/...',
                  isDense: true,
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(t('Cancel')),
        ),
        if (_pasteLinkMode)
          FilledButton(
            onPressed: (_busy || _urlCtrl.text.trim().isEmpty)
                ? null
                : _fetchFromUrl,
            child: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(t('Fetch playlist')),
          ),
      ],
    );
  }
}

class _BulkZipEntry {
  _BulkZipEntry({
    required this.filename,
    required this.preview,
    required this.importToFavorites,
  });

  final String filename;
  final UiPlaylistImportPreview preview;
  bool selected = true;
  bool importToFavorites;
}

class _BulkZipImportDialog extends StatefulWidget {
  const _BulkZipImportDialog({
    required this.controller,
    required this.entries,
  });

  final PlayerController controller;
  final List<_BulkZipEntry> entries;

  @override
  State<_BulkZipImportDialog> createState() => _BulkZipImportDialogState();
}

class _BulkZipImportDialogState extends State<_BulkZipImportDialog> {
  bool _keepMissing = true;
  bool _importing = false;
  String? _error;

  int get _selectedCount => widget.entries.where((e) => e.selected).length;

  Future<void> _commitAll() async {
    final chosen = widget.entries.where((e) => e.selected).toList();
    if (chosen.isEmpty) return;

    setState(() {
      _importing = true;
      _error = null;
    });
    int importedPlaylists = 0;
    int totalMatched = 0;
    int totalPending = 0;
    UiPlaylistInfo? firstCreated;
    bool touchedFavorites = false;

    try {
      for (final item in chosen) {
        final pending = _keepMissing
            ? item.preview.unmatchedEntries
            : const <UiPendingTrackInput>[];
        if (item.preview.matchedTrackIds.isEmpty && pending.isEmpty) continue;
        if (item.importToFavorites) {
          final res = await favoritesCommitImportWithPending(
            trackIds: item.preview.matchedTrackIds,
            pending: pending,
          );
          totalMatched += res.matchedAdded;
          totalPending += res.pendingAdded;
          touchedFavorites = true;
        } else {
          final created = await playlistsCommitImportWithPending(
            name: item.preview.suggestedName,
            trackIds: item.preview.matchedTrackIds,
            pending: pending,
          );
          firstCreated ??= created;
          importedPlaylists++;
          totalMatched += item.preview.matchedTrackIds.length;
          totalPending += pending.length;
        }
      }
      if (touchedFavorites) {
        await widget.controller.refreshFavorites();
      }
      if (importedPlaylists > 0) {
        await widget.controller.refreshPlaylists();
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t(
              'Imported {lists} playlists ({matched} local + {pending} cloud tracks)',
              {
                'lists': '${importedPlaylists + (touchedFavorites ? 1 : 0)}',
                'matched': '$totalMatched',
                'pending': '$totalPending',
              },
            ),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.of(context).pop(firstCreated);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _error = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: BorderSide(color: AppTheme.hairline),
      ),
      title: Row(
        children: [
          Icon(AppIcons.queue, size: 18, color: AppTheme.accent500),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t('Bulk ZIP import ({n} lists)', {
                'n': '${widget.entries.length}',
              }),
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc100,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              value: _keepMissing,
              onChanged: _importing
                  ? null
                  : (v) => setState(() => _keepMissing = v ?? true),
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(
                t('Keep missing tracks to stream & download on tap'),
                style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc200),
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Container(
                decoration: BoxDecoration(
                  color: AppTheme.zinc950,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  border: Border.all(color: AppTheme.hairline),
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: widget.entries.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: AppTheme.hairline),
                  itemBuilder: (_, i) {
                    final item = widget.entries[i];
                    final p = item.preview;
                    return CheckboxListTile(
                      value: item.selected,
                      onChanged: _importing
                          ? null
                          : (v) => setState(() => item.selected = v ?? false),
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        p.suggestedName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.zinc100,
                        ),
                      ),
                      subtitle: Text(
                        '${p.matchedCount}/${p.totalEntries} · ${item.importToFavorites ? t('Favorites') : t('New playlist')}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.zinc400,
                        ),
                      ),
                      secondary: TextButton(
                        onPressed: _importing
                            ? null
                            : () => setState(
                                  () => item.importToFavorites =
                                      !item.importToFavorites,
                                ),
                        child: Text(
                          item.importToFavorites
                              ? t('Favorites')
                              : t('Playlist'),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: AppTheme.danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _importing ? null : () => Navigator.of(context).pop(),
          child: Text(t('Cancel')),
        ),
        FilledButton(
          onPressed: (_importing || _selectedCount == 0) ? null : _commitAll,
          child: _importing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(t('Import {n} lists', {'n': '$_selectedCount'})),
        ),
      ],
    );
  }
}
