import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Opens the Audio Quality & Duplicates manager (full screen on narrow screens,
/// spacious dialog on desktop).
Future<void> showQualityDuplicatesView({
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
            title: Text(t('Audio quality & duplicates')),
          ),
          body: _QualityDuplicatesBody(controller: controller),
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
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 680),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Icon(AppIcons.albums, size: 18, color: AppTheme.accent500),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      t('Audio quality & duplicates'),
                      style: AppTheme.displayStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(AppIcons.close, size: 18, color: AppTheme.zinc400),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: AppTheme.hairline),
            Expanded(child: _QualityDuplicatesBody(controller: controller)),
          ],
        ),
      ),
    ),
  );
}

class _QualityDuplicatesBody extends StatefulWidget {
  const _QualityDuplicatesBody({required this.controller});

  final PlayerController controller;

  @override
  State<_QualityDuplicatesBody> createState() => _QualityDuplicatesBodyState();
}

class _QualityDuplicatesBodyState extends State<_QualityDuplicatesBody> {
  UiQualitySummary? _summary;
  List<UiDuplicateGroup> _groups = const [];
  bool _loading = true;
  bool _analyzing = false;
  int _analyzedSoFar = 0;
  bool _busyAction = false;
  String? _statusMessage;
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
      final summary = await libraryQualitySummary();
      final groups = await libraryFindDuplicates();
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _groups = groups;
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

  Future<void> _analyzeAll() async {
    if (_analyzing) return;
    setState(() {
      _analyzing = true;
      _analyzedSoFar = 0;
      _statusMessage = null;
      _error = null;
    });
    try {
      while (mounted) {
        final updated = await libraryAnalyzeQuality(batchLimit: 500);
        if (updated == 0) break;
        _analyzedSoFar += updated;
        final summary = await libraryQualitySummary();
        if (!mounted) break;
        setState(() => _summary = summary);
      }
      await _load();
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        _statusMessage = _analyzedSoFar > 0
            ? t('Analyzed {n} tracks', {'n': '$_analyzedSoFar'})
            : t('All tracks are already analyzed');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _analyzing = false;
        _error = '$e';
      });
    }
  }

  Future<void> _hideLowerQualityAll() async {
    if (_busyAction) return;
    setState(() {
      _busyAction = true;
      _statusMessage = null;
      _error = null;
    });
    try {
      final hidden = await libraryHideLowerQualityDuplicates();
      await widget.controller.notifyLibraryChanged();
      await _load();
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _statusMessage = hidden > 0
            ? t(
                'Hidden {n} lower-quality copies (files kept on disk)',
                {'n': '$hidden'},
              )
            : t('All lower-quality copies are already hidden');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busyAction = false;
        _error = '$e';
      });
    }
  }

  Future<void> _toggleHidden(UiDuplicateTrack track) async {
    if (_busyAction) return;
    setState(() => _busyAction = true);
    try {
      await librarySetTrackHidden(trackId: track.id, hidden: !track.hidden);
      await widget.controller.notifyLibraryChanged();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _confirmDelete(UiDuplicateTrack track) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          side: BorderSide(color: AppTheme.hairline),
        ),
        title: Text(t('Delete duplicate file?')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t(
                'This permanently deletes the audio file from your device. You can hide it instead if you want to keep the file.',
              ),
              style: TextStyle(fontSize: 13, color: AppTheme.zinc100),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.zinc950,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: AppTheme.hairline),
              ),
              child: Text(
                track.path,
                style: AppTheme.monoStyle(fontSize: 11, color: AppTheme.zinc400),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(t('Delete file')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busyAction = true);
    try {
      await libraryDeleteDuplicateTrack(trackId: track.id);
      await widget.controller.notifyLibraryChanged();
      await _load();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _summary == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final summary = _summary;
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
              style: TextStyle(fontSize: 12.5, color: AppTheme.danger),
            ),
          ),
        ],
        if (_statusMessage != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: AppTheme.accent500.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.accent500.withValues(alpha: 0.35)),
            ),
            child: Text(
              _statusMessage!,
              style: TextStyle(fontSize: 12.5, color: AppTheme.accent500),
            ),
          ),
        ],
        if (summary != null) _buildQualityOverview(summary),
        const SizedBox(height: 18),
        _buildDuplicatesHeader(summary),
        const SizedBox(height: 10),
        if (_groups.isEmpty)
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppTheme.zinc800,
              borderRadius: BorderRadius.circular(AppTheme.radiusSm),
              border: Border.all(color: AppTheme.hairline),
            ),
            child: Text(
              t('No duplicate songs found in your library.'),
              style: TextStyle(fontSize: 13, color: AppTheme.zinc400),
            ),
          )
        else
          ..._groups.map(_buildDuplicateGroupCard),
      ],
    );
  }

  Widget _buildQualityOverview(UiQualitySummary s) {
    final total = s.totalTracks.toInt();
    final analyzed = s.analyzedTracks.toInt();
    final unanalyzed = s.unanalyzedTracks.toInt();

    final tiers = [
      (t('Hi-Res'), s.hiResCount.toInt(), const Color(0xFF4B9F78)),
      (t('Lossless'), s.losslessCount.toInt(), AppTheme.accent500),
      (t('High'), s.highCount.toInt(), const Color(0xFF6B8FD4)),
      (t('Standard'), s.standardCount.toInt(), const Color(0xFFD09A4F)),
      (t('Low'), s.lowCount.toInt(), AppTheme.danger),
    ];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.zinc800,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(color: AppTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t('Library quality breakdown'),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      unanalyzed > 0
                          ? t(
                              '{analyzed} of {total} tracks analyzed ({pending} pending)',
                              {
                                'analyzed': '$analyzed',
                                'total': '$total',
                                'pending': '$unanalyzed',
                              },
                            )
                          : t('{total} tracks analyzed', {'total': '$total'}),
                      style: TextStyle(fontSize: 12, color: AppTheme.zinc400),
                    ),
                  ],
                ),
              ),
              if (unanalyzed > 0 || _analyzing)
                FilledButton.icon(
                  onPressed: _analyzing ? null : _analyzeAll,
                  icon: _analyzing
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(AppIcons.refresh, size: 15),
                  label: Text(
                    _analyzing
                        ? '${t('Analyzing')} ($_analyzedSoFar)'
                        : t('Analyze library'),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (analyzed > 0) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              child: SizedBox(
                height: 10,
                child: Row(
                  children: [
                    for (final (_, count, color) in tiers)
                      if (count > 0)
                        Expanded(
                          flex: count,
                          child: Container(color: color),
                        ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 14,
              runSpacing: 6,
              children: [
                for (final (label, count, color) in tiers)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '$label: $count',
                        style: AppTheme.monoStyle(
                          fontSize: 11.5,
                          color: AppTheme.zinc100,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDuplicatesHeader(UiQualitySummary? s) {
    final groups = s?.duplicateGroups.toInt() ?? _groups.length;
    final extra = s?.extraDuplicateTracks.toInt() ?? 0;
    final bytes = s?.reclaimableBytes.toInt() ?? 0;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t('Duplicate tracks'),
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.zinc100,
                ),
              ),
              if (groups > 0)
                Text(
                  t(
                    '{groups} groups · {extra} extra copies ({size})',
                    {
                      'groups': '$groups',
                      'extra': '$extra',
                      'size': _formatBytes(bytes),
                    },
                  ),
                  style: TextStyle(fontSize: 12, color: AppTheme.zinc400),
                ),
            ],
          ),
        ),
        if (_groups.isNotEmpty)
          OutlinedButton.icon(
            onPressed: _busyAction ? null : _hideLowerQualityAll,
            icon: Icon(AppIcons.eyeOff, size: 15),
            label: Text(t('Hide lower-quality copies')),
          ),
      ],
    );
  }

  Widget _buildDuplicateGroupCard(UiDuplicateGroup group) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: AppTheme.zinc800,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(color: AppTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${group.displayTitle} — ${group.displayArtist}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.zinc100,
                    ),
                  ),
                ),
                Text(
                  '${group.tracks.length}×',
                  style: AppTheme.monoStyle(
                    fontSize: 11.5,
                    color: AppTheme.zinc400,
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: AppTheme.hairline),
          for (var i = 0; i < group.tracks.length; i++) ...[
            if (i > 0) Divider(height: 1, color: AppTheme.hairline),
            _buildDuplicateRow(group.tracks[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildDuplicateRow(UiDuplicateTrack track) {
    final tierColor = _tierColor(track.qualityTier);
    final specs = <String>[
      track.codec,
      if (track.bitrateKbps != null && track.bitrateKbps! > 0)
        '${track.bitrateKbps} kbps',
      if (track.sampleRateHz != null && track.sampleRateHz! > 0)
        '${(track.sampleRateHz! / 1000).toStringAsFixed(1)} kHz',
      if (track.bitDepth != null && track.bitDepth! > 0) '${track.bitDepth}-bit',
      _formatBytes(track.fileSize.toInt()),
    ].join(' · ');

    return Opacity(
      opacity: track.hidden ? 0.55 : 1.0,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: tierColor.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: tierColor.withValues(alpha: 0.4)),
              ),
              child: Text(
                '${track.qualityScore}',
                style: AppTheme.monoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: tierColor,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        specs,
                        style: AppTheme.monoStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.zinc100,
                        ),
                      ),
                      if (track.recommendedKeep)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.accent500.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            t('Recommended'),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.accent500,
                            ),
                          ),
                        ),
                      if (track.hidden)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: AppTheme.zinc400.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            t('Hidden'),
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.zinc400,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    track.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: AppTheme.zinc400),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: track.hidden ? t('Unhide') : t('Hide'),
              icon: Icon(
                track.hidden ? AppIcons.eye : AppIcons.eyeOff,
                size: 16,
                color: AppTheme.zinc400,
              ),
              onPressed: _busyAction ? null : () => _toggleHidden(track),
            ),
            IconButton(
              tooltip: t('Delete file'),
              icon: Icon(AppIcons.delete, size: 16, color: AppTheme.danger),
              onPressed: _busyAction ? null : () => _confirmDelete(track),
            ),
          ],
        ),
      ),
    );
  }

  Color _tierColor(String tier) {
    switch (tier) {
      case 'hi_res':
        return const Color(0xFF4B9F78);
      case 'lossless':
        return AppTheme.accent500;
      case 'high':
        return const Color(0xFF6B8FD4);
      case 'standard':
        return const Color(0xFFD09A4F);
      default:
        return AppTheme.danger;
    }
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
