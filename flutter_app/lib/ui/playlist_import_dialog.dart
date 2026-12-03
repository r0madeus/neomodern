import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens a file picker for M3U/M3U8 or CSV (Spotify/Exportify, YouTube Music,
/// Google Takeout) and displays a local library match preview before importing.
Future<UiPlaylistInfo?> showPlaylistImportDialog({
  required BuildContext context,
  required PlayerController controller,
}) async {
  final files = await FilePicker.pickFiles(
    dialogTitle: t('Import playlist (M3U / CSV)'),
    type: Platform.isAndroid ? FileType.any : FileType.custom,
    allowedExtensions: Platform.isAndroid ? null : const ['m3u', 'm3u8', 'csv'],
  );
  if (files.isEmpty) return null;
  final file = files.first;

  UiPlaylistImportPreview preview;
  try {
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
  } catch (e) {
    if (context.mounted) {
      controller.reportError('$e');
    }
    return null;
  }

  if (!context.mounted) return null;
  return showDialog<UiPlaylistInfo>(
    context: context,
    builder: (ctx) => _PlaylistImportPreviewDialog(
      controller: controller,
      preview: preview,
    ),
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
        borderRadius: BorderRadius.circular(14),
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
              borderRadius: BorderRadius.circular(6),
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
                borderRadius: BorderRadius.circular(10),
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
                  borderRadius: BorderRadius.circular(8),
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
