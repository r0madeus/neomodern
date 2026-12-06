import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens the batch missing-metadata scanner dialog so users can review and
/// apply high-confidence MusicBrainz matches across their entire archive.
Future<void> showBatchMetadataDialog(
  BuildContext context, {
  required PlayerController controller,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => BatchMetadataDialog(controller: controller),
  );
}

class _ProposedMatch {
  _ProposedMatch.album({
    required this.albumId,
    required this.currentTitle,
    required this.currentSubtitle,
    required UiAlbumMatchCandidate candidate,
  })  : isAlbum = true,
        trackId = null,
        candidate = candidate,
        trackCandidate = null,
        selected = candidate.score >= 90;

  _ProposedMatch.track({
    required this.trackId,
    required this.currentTitle,
    required this.currentSubtitle,
    required UiTrackMatchCandidate candidate,
  })  : isAlbum = false,
        albumId = null,
        candidate = null,
        trackCandidate = candidate,
        selected = candidate.score >= 90;

  final bool isAlbum;
  final PlatformInt64? albumId;
  final PlatformInt64? trackId;
  final String currentTitle;
  final String currentSubtitle;
  final UiAlbumMatchCandidate? candidate;
  final UiTrackMatchCandidate? trackCandidate;
  bool selected;

  int get score => isAlbum ? candidate!.score : trackCandidate!.score;
  String get matchedTitle => isAlbum ? candidate!.title : trackCandidate!.title;
  String get matchedSubtitle {
    if (isAlbum) {
      final c = candidate!;
      return [
        c.artist,
        if (c.year != null) '${c.year}',
      ].where((s) => s.isNotEmpty).join(' · ');
    }
    final c = trackCandidate!;
    return [
      c.artist,
      c.album,
      if (c.year != null) '${c.year}',
    ].where((s) => s.isNotEmpty).join(' · ');
  }
}

class BatchMetadataDialog extends StatefulWidget {
  const BatchMetadataDialog({
    super.key,
    required this.controller,
  });

  final PlayerController controller;

  @override
  State<BatchMetadataDialog> createState() => _BatchMetadataDialogState();
}

class _BatchMetadataDialogState extends State<BatchMetadataDialog> {
  static const int _minScore = 85;
  static const int _maxScanItems = 150;

  bool _scanning = false;
  bool _applying = false;
  bool _cancelled = false;
  bool _downloadCovers = true;
  bool _scanFinished = false;

  int _totalToScan = 0;
  int _scannedCount = 0;
  String _currentLabel = '';
  int _appliedCount = 0;
  int _applyTotal = 0;
  String? _statusMessage;
  String? _error;

  final List<_ProposedMatch> _matches = [];

  Future<void> _startScan() async {
    final ctrl = widget.controller;
    if (ctrl.offlineMode || ctrl.netSettings?.metadata == false) {
      setState(() {
        _error = t(
          'Metadata matching is disabled. Enable it in Modules and turn off Offline Mode.',
        );
      });
      return;
    }

    setState(() {
      _scanning = true;
      _cancelled = false;
      _scanFinished = false;
      _error = null;
      _statusMessage = null;
      _matches.clear();
      _scannedCount = 0;
      _totalToScan = 0;
      _currentLabel = '';
    });

    try {
      // 1. Collect albums missing year or cover.
      final albumsToScan = <UiAlbumRow>[];
      const pageSize = 200;
      var offset = 0;
      while (albumsToScan.length < _maxScanItems) {
        final items = await libraryAlbumsPage(offset: offset, limit: pageSize);
        if (items.isEmpty) break;
        for (final a in items) {
          final missingCover = a.cover == null || a.cover!.isEmpty;
          final missingYear = a.year == null;
          if (missingCover || missingYear) {
            albumsToScan.add(a);
            if (albumsToScan.length >= _maxScanItems) break;
          }
        }
        offset += items.length;
        if (items.length < pageSize) break;
      }

      // 2. Collect standalone tracks missing artist or album.
      final tracksToScan = <UiTrackRow>[];
      final remainingBudget = (_maxScanItems - albumsToScan.length).clamp(0, 80);
      if (remainingBudget > 0) {
        var tOffset = 0;
        while (tracksToScan.length < remainingBudget) {
          final items = await libraryTracksPage(
            offset: tOffset,
            limit: pageSize,
          );
          if (items.isEmpty) break;
          for (final tr in items) {
            final missingMeta =
                tr.artist.trim().isEmpty || tr.album.trim().isEmpty;
            if (missingMeta && tr.title.trim().isNotEmpty) {
              tracksToScan.add(tr);
              if (tracksToScan.length >= remainingBudget) break;
            }
          }
          tOffset += items.length;
          if (items.length < pageSize) break;
        }
      }

      if (!mounted) return;
      final total = albumsToScan.length + tracksToScan.length;
      if (total == 0) {
        setState(() {
          _scanning = false;
          _scanFinished = true;
          _statusMessage = t('All albums and tracks already have complete tags.');
        });
        return;
      }

      setState(() => _totalToScan = total);

      for (final a in albumsToScan) {
        if (_cancelled || !mounted) break;
        setState(() => _currentLabel = a.title);
        try {
          final cands = await ctrl.matchAlbumMetadata(a.id);
          if (cands.isNotEmpty && cands.first.score >= _minScore) {
            _matches.add(
              _ProposedMatch.album(
                albumId: a.id,
                currentTitle: a.title,
                currentSubtitle: a.albumArtist,
                candidate: cands.first,
              ),
            );
          }
        } catch (_) {}
        if (mounted) setState(() => _scannedCount++);
      }

      for (final tr in tracksToScan) {
        if (_cancelled || !mounted) break;
        setState(() => _currentLabel = tr.title);
        try {
          final cands = await ctrl.matchTrackMetadata(tr.id);
          if (cands.isNotEmpty && cands.first.score >= _minScore) {
            _matches.add(
              _ProposedMatch.track(
                trackId: tr.id,
                currentTitle: tr.title,
                currentSubtitle: tr.artist,
                candidate: cands.first,
              ),
            );
          }
        } catch (_) {}
        if (mounted) setState(() => _scannedCount++);
      }

      if (!mounted) return;
      setState(() {
        _scanning = false;
        _scanFinished = true;
        _currentLabel = '';
        if (_matches.isEmpty) {
          _statusMessage = t(
            'No high-confidence matches found for the scanned items.',
          );
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _applySelected() async {
    final chosen = _matches.where((m) => m.selected).toList();
    if (chosen.isEmpty) return;

    setState(() {
      _applying = true;
      _cancelled = false;
      _error = null;
      _appliedCount = 0;
      _applyTotal = chosen.length;
    });

    final ctrl = widget.controller;
    var ok = 0;
    for (final m in chosen) {
      if (_cancelled || !mounted) break;
      setState(() => _currentLabel = m.matchedTitle);
      try {
        if (m.isAlbum) {
          await ctrl.applyAlbumMetadata(
            albumId: m.albumId!,
            releaseMbid: m.candidate!.releaseMbid,
            downloadCover: _downloadCovers,
          );
        } else {
          await ctrl.applyTrackMetadata(
            m.trackId!,
            m.trackCandidate!.candidateId,
          );
        }
        ok++;
        _matches.remove(m);
      } catch (_) {}
      if (mounted) setState(() => _appliedCount++);
    }

    if (!mounted) return;
    setState(() {
      _applying = false;
      _currentLabel = '';
      _statusMessage = t('Updated {n} items.', {'n': ok});
    });
  }

  @override
  Widget build(BuildContext context) {
    final selectedCount = _matches.where((m) => m.selected).length;
    final busy = _scanning || _applying;

    return Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 620),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(AppIcons.tag, size: 20, color: AppTheme.accent400),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t('Complete missing tags'),
                      style: AppTheme.displayStyle(
                        fontSize: 21,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: t('Close'),
                    onPressed: busy ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(
                      AppIcons.close,
                      size: 18,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                t(
                  'Scans albums missing covers or years and tracks missing artist/album tags via MusicBrainz. Only high-confidence matches (85%+) are shown for review.',
                ),
                style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
              ),
              const SizedBox(height: 14),
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(
                      color: AppTheme.danger.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    _error!,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.danger,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              if (_scanning || _applying) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _scanning
                            ? _currentLabel.isEmpty
                                ? t('Scanning library...')
                                : _currentLabel
                            : t('Applying: {name}', {'name': _currentLabel}),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.zinc200,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _scanning
                          ? '$_scannedCount / $_totalToScan'
                          : '$_appliedCount / $_applyTotal',
                      style: AppTheme.monoStyle(
                        fontSize: 12,
                        color: AppTheme.accent400,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: _scanning
                      ? (_totalToScan > 0 ? _scannedCount / _totalToScan : null)
                      : (_applyTotal > 0 ? _appliedCount / _applyTotal : null),
                  backgroundColor: AppTheme.zinc950,
                  color: AppTheme.accent500,
                ),
                const SizedBox(height: 12),
              ],
              if (_statusMessage != null) ...[
                Text(
                  _statusMessage!,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppTheme.accent400,
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (_matches.isNotEmpty) ...[
                Row(
                  children: [
                    Text(
                      t('{n} matches ready', {'n': _matches.length}),
                      style: AppTheme.monoStyle(
                        fontSize: 11.5,
                        color: AppTheme.zinc400,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => setState(() {
                                final allSelected =
                                    _matches.every((m) => m.selected);
                                for (final m in _matches) {
                                  m.selected = !allSelected;
                                }
                              }),
                      child: Text(
                        _matches.every((m) => m.selected)
                            ? t('Clear selection')
                            : t('Select all'),
                      ),
                    ),
                  ],
                ),
                const Divider(height: 1, color: AppTheme.hairline),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: _matches.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, color: AppTheme.hairline),
                    itemBuilder: (context, index) {
                      final m = _matches[index];
                      return CheckboxListTile(
                        value: m.selected,
                        onChanged: busy
                            ? null
                            : (v) => setState(() => m.selected = v ?? false),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        activeColor: AppTheme.accent500,
                        checkColor: AppTheme.zinc950,
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                m.matchedTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.accent500.withValues(
                                  alpha: 0.16,
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '${m.score}%',
                                style: AppTheme.monoStyle(
                                  fontSize: 11,
                                  color: AppTheme.accent400,
                                ),
                              ),
                            ),
                          ],
                        ),
                        subtitle: Text(
                          '${m.isAlbum ? t('Album') : t('Track')} · ${m.matchedSubtitle}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  value: _downloadCovers,
                  onChanged: busy
                      ? null
                      : (v) => setState(() => _downloadCovers = v ?? true),
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  activeColor: AppTheme.accent500,
                  checkColor: AppTheme.zinc950,
                  title: Text(
                    t('Download missing album covers'),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.zinc300,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (busy)
                    OutlinedButton(
                      onPressed: () => setState(() => _cancelled = true),
                      child: Text(t('Stop')),
                    )
                  else ...[
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(t('Close')),
                    ),
                    const SizedBox(width: 8),
                    if (_matches.isEmpty)
                      FilledButton.icon(
                        onPressed: _startScan,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.accent500,
                          foregroundColor: AppTheme.zinc950,
                        ),
                        icon: const Icon(AppIcons.search, size: 16),
                        label: Text(
                          _scanFinished ? t('Scan again') : t('Start scan'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      )
                    else
                      FilledButton.icon(
                        onPressed: selectedCount > 0 ? _applySelected : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.accent500,
                          foregroundColor: AppTheme.zinc950,
                        ),
                        icon: const Icon(AppIcons.saveChecked, size: 16),
                        label: Text(
                          t('Apply selected ({n})', {'n': selectedCount}),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
