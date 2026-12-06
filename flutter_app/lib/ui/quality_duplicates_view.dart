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
  bool _verifyingPcm = false;
  int _verifiedPcmSoFar = 0;
  final Set<int> _verifyingTrackIds = {};
  final Map<int, UiPcmVerification> _livePcm = {};
  final Set<int> _expandedSpectrumIds = {};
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

  Future<void> _verifyLosslessAll() async {
    if (_verifyingPcm) return;
    setState(() {
      _verifyingPcm = true;
      _verifiedPcmSoFar = 0;
      _statusMessage = null;
      _error = null;
    });
    try {
      while (mounted) {
        final updated = await libraryVerifyLosslessBatch(batchLimit: 8);
        if (updated == 0) break;
        _verifiedPcmSoFar += updated;
        final summary = await libraryQualitySummary();
        if (!mounted) break;
        setState(() => _summary = summary);
      }
      await _load();
      if (!mounted) return;
      setState(() {
        _verifyingPcm = false;
        _statusMessage = _verifiedPcmSoFar > 0
            ? t('Verified {n} lossless tracks via PCM', {'n': '$_verifiedPcmSoFar'})
            : t('All lossless tracks are already verified');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifyingPcm = false;
        _error = '$e';
      });
    }
  }

  Future<void> _inspectTrackPcm(UiDuplicateTrack track) async {
    final hasCached =
        track.pcmVerdict != null || _livePcm.containsKey(track.id);
    if (hasCached) {
      setState(() {
        if (!_expandedSpectrumIds.remove(track.id)) {
          _expandedSpectrumIds.add(track.id);
        }
      });
      return;
    }
    if (_verifyingTrackIds.contains(track.id)) return;
    setState(() {
      _verifyingTrackIds.add(track.id);
      _error = null;
    });
    try {
      final res = await libraryVerifyTrackPcm(trackId: track.id, force: false);
      if (!mounted) return;
      setState(() {
        _livePcm[track.id] = res;
        _expandedSpectrumIds.add(track.id);
        _verifyingTrackIds.remove(track.id);
      });
      // Refresh summary & duplicate ranking in case a suspect transcode changed rank.
      await _load();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _verifyingTrackIds.remove(track.id);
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
      (t('Hi-Res'), s.hiResCount.toInt(), AppTheme.statusOk),
      (t('Lossless'), s.losslessCount.toInt(), AppTheme.accent500),
      (t('High'), s.highCount.toInt(), AppTheme.zinc200),
      (t('Standard'), s.standardCount.toInt(), AppTheme.statusWarn),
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
            if (s.hiResCount.toInt() + s.losslessCount.toInt() > 0 ||
                s.verifiedLosslessCount.toInt() +
                        s.suspectTranscodeCount.toInt() +
                        s.paddedBitDepthCount.toInt() >
                    0) ...[
              const SizedBox(height: 12),
              Divider(height: 1, color: AppTheme.hairline),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('PCM verification (spectral & bit-depth)'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.zinc200,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 12,
                          runSpacing: 4,
                          children: [
                            _pcmMetricChip(
                              t('Verified'),
                              s.verifiedLosslessCount.toInt(),
                              AppTheme.statusOk,
                            ),
                            if (s.suspectTranscodeCount.toInt() > 0)
                              _pcmMetricChip(
                                t('Suspect transcode'),
                                s.suspectTranscodeCount.toInt(),
                                AppTheme.signalRec,
                              ),
                            if (s.paddedBitDepthCount.toInt() > 0)
                              _pcmMetricChip(
                                t('Padded 24→16 bit'),
                                s.paddedBitDepthCount.toInt(),
                                AppTheme.statusWarn,
                              ),
                            if (s.unverifiedLosslessCount.toInt() > 0)
                              _pcmMetricChip(
                                t('Unverified'),
                                s.unverifiedLosslessCount.toInt(),
                                AppTheme.zinc400,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (s.unverifiedLosslessCount.toInt() > 0 || _verifyingPcm)
                    OutlinedButton.icon(
                      onPressed: _verifyingPcm ? null : _verifyLosslessAll,
                      icon: _verifyingPcm
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(AppIcons.recap, size: 14),
                      label: Text(
                        _verifyingPcm
                            ? '${t('Verifying PCM')} ($_verifiedPcmSoFar)'
                            : t('Verify lossless (PCM)'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _pcmMetricChip(String label, int count, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          '$label: $count',
          style: AppTheme.monoStyle(fontSize: 11, color: color),
        ),
      ],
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
    final live = _livePcm[track.id];
    final verdict = live?.verdict ?? track.pcmVerdict;
    final cutoffHz = live?.cutoffHz ?? track.pcmCutoffHz;
    final effectiveBits = live?.effectiveBitDepth ?? track.pcmEffectiveBits;
    final drDb = live?.dynamicRangeDb ?? track.pcmDrDb;
    final clipPct = live?.clippingPct ?? track.pcmClippingPct;
    final spectrum = (live != null && live.spectrumBins.isNotEmpty)
        ? live.spectrumBins
        : track.pcmSpectrumBins;
    final sampleRateHz = live?.sampleRateHz ?? track.sampleRateHz ?? 44100;
    final isVerifying = _verifyingTrackIds.contains(track.id);
    final showSpectrum =
        _expandedSpectrumIds.contains(track.id) && spectrum.isNotEmpty;

    final specs = <String>[
      track.codec,
      if (track.bitrateKbps != null && track.bitrateKbps! > 0)
        '${track.bitrateKbps} kbps',
      if (track.sampleRateHz != null && track.sampleRateHz! > 0)
        '${(track.sampleRateHz! / 1000).toStringAsFixed(1)} kHz',
      if (track.bitDepth != null && track.bitDepth! > 0) '${track.bitDepth}-bit',
      _formatBytes(track.fileSize.toInt()),
    ].join(' · ');

    final pcmMeta = verdict == null
        ? null
        : <String>[
            if (cutoffHz != null && cutoffHz > 0)
              'CUTOFF ${(cutoffHz / 1000).toStringAsFixed(1)} kHz',
            if (effectiveBits != null && effectiveBits > 0)
              'EFF $effectiveBits-BIT',
            if (drDb != null && drDb > 0) 'DR ${drDb.toStringAsFixed(1)}',
            if (clipPct != null) 'CLIP ${clipPct.toStringAsFixed(1)}%',
          ].join(' · ');

    return Opacity(
      opacity: track.hidden ? 0.55 : 1.0,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: tierColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(
                      color: tierColor.withValues(alpha: 0.4),
                    ),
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
                                color: AppTheme.accent500.withValues(
                                  alpha: 0.16,
                                ),
                                borderRadius: BorderRadius.circular(
                                  AppTheme.radiusXs,
                                ),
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
                          if (verdict != null)
                            _buildVerdictBadge(verdict, cutoffHz),
                          if (track.hidden)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.zinc400.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(
                                  AppTheme.radiusXs,
                                ),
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
                      if (pcmMeta != null && pcmMeta.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          pcmMeta,
                          style: AppTheme.monoStyle(
                            fontSize: 10.5,
                            color: AppTheme.zinc300,
                          ),
                        ),
                      ],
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
                const SizedBox(width: 4),
                IconButton(
                  tooltip: t('Inspect spectrum (PCM)'),
                  icon: isVerifying
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          AppIcons.recap,
                          size: 16,
                          color: showSpectrum
                              ? AppTheme.accent500
                              : (verdict != null
                                    ? AppTheme.zinc200
                                    : AppTheme.zinc400),
                        ),
                  onPressed: isVerifying ? null : () => _inspectTrackPcm(track),
                ),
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
            if (showSpectrum) ...[
              const SizedBox(height: 10),
              _MiniSpectrumChart(
                bins: spectrum,
                cutoffHz: cutoffHz ?? 0,
                sampleRateHz: sampleRateHz,
                isSuspect: verdict == 'suspect_transcode',
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildVerdictBadge(String verdict, int? cutoffHz) {
    final (String label, Color color) = switch (verdict) {
      'verified_lossless' => ('VERIFIED', AppTheme.statusOk),
      'suspect_transcode' => (
        cutoffHz != null && cutoffHz > 0
            ? 'SUSPECT · ${(cutoffHz / 1000).toStringAsFixed(1)} kHz'
            : 'SUSPECT TRANSCODE',
        AppTheme.signalRec,
      ),
      'padded_bit_depth' => ('PADDED 16-BIT', AppTheme.statusWarn),
      'lossy' => ('LOSSY', AppTheme.zinc400),
      _ => ('INCONCLUSIVE', AppTheme.zinc400),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: AppTheme.monoStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Color _tierColor(String tier) {
    switch (tier) {
      case 'hi_res':
        return AppTheme.statusOk;
      case 'lossless':
        return AppTheme.accent500;
      case 'high':
        return AppTheme.zinc200;
      case 'standard':
        return AppTheme.statusWarn;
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

/// Compact 64-bin FFT power spectrum ("Mini-Spek") rendered in Monochrome + REC
/// with a vertical cutoff frequency marker.
class _MiniSpectrumChart extends StatelessWidget {
  const _MiniSpectrumChart({
    required this.bins,
    required this.cutoffHz,
    required this.sampleRateHz,
    required this.isSuspect,
  });

  final List<int> bins;
  final int cutoffHz;
  final int sampleRateHz;
  final bool isSuspect;

  @override
  Widget build(BuildContext context) {
    final nyquistKhz = (sampleRateHz / 2000.0).clamp(8.0, 96.0);
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      decoration: BoxDecoration(
        color: AppTheme.zinc950,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(color: AppTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 54,
            child: CustomPaint(
              painter: _SpectrumPainter(
                bins: bins,
                cutoffRatio: sampleRateHz > 0
                    ? (cutoffHz / (sampleRateHz / 2.0)).clamp(0.0, 1.0)
                    : 0.0,
                barColor: AppTheme.accent500,
                markerColor: isSuspect ? AppTheme.signalRec : AppTheme.statusOk,
                gridColor: AppTheme.hairline,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '0 kHz',
                style: AppTheme.monoStyle(fontSize: 9.5, color: AppTheme.zinc500),
              ),
              Text(
                '${(nyquistKhz * 0.5).toStringAsFixed(1)} kHz',
                style: AppTheme.monoStyle(fontSize: 9.5, color: AppTheme.zinc500),
              ),
              Text(
                '${nyquistKhz.toStringAsFixed(1)} kHz',
                style: AppTheme.monoStyle(fontSize: 9.5, color: AppTheme.zinc500),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SpectrumPainter extends CustomPainter {
  const _SpectrumPainter({
    required this.bins,
    required this.cutoffRatio,
    required this.barColor,
    required this.markerColor,
    required this.gridColor,
  });

  final List<int> bins;
  final double cutoffRatio;
  final Color barColor;
  final Color markerColor;
  final Color gridColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (bins.isEmpty || size.width <= 0 || size.height <= 0) return;

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    // Horizontal -48 dB reference line.
    canvas.drawLine(
      Offset(0, size.height * 0.5),
      Offset(size.width, size.height * 0.5),
      gridPaint,
    );

    final barPaint = Paint()..color = barColor.withValues(alpha: 0.85);
    final step = size.width / bins.length;
    final barW = (step - 1.0).clamp(1.0, step);
    for (var i = 0; i < bins.length; i++) {
      final h = (bins[i].clamp(0, 255) / 255.0) * size.height;
      if (h <= 0.5) continue;
      canvas.drawRect(
        Rect.fromLTWH(i * step, size.height - h, barW, h),
        barPaint,
      );
    }

    if (cutoffRatio > 0.05 && cutoffRatio < 0.99) {
      final x = cutoffRatio * size.width;
      final markerPaint = Paint()
        ..color = markerColor
        ..strokeWidth = 1.25;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), markerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SpectrumPainter old) {
    return old.cutoffRatio != cutoffRatio ||
        old.bins != bins ||
        old.markerColor != markerColor;
  }
}
