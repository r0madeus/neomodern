import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/track_metadata_match_dialog.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';

enum _DownloadFilter { all, active, failed, completed }

/// Cross-platform Downloads tracker for both desktop sidebar and mobile Library.
///
/// Surfaces active progress, completed output folders, and full selectable
/// error diagnostics for failed download jobs.
class DownloadsView extends StatefulWidget {
  const DownloadsView({
    super.key,
    required this.controller,
    this.compact = false,
    this.jobsOverride,
    this.reviewsOverride,
  });

  final PlayerController controller;
  final bool compact;
  final List<UiDownloadJob>? jobsOverride;
  final List<UiTagReviewItem>? reviewsOverride;

  @override
  State<DownloadsView> createState() => _DownloadsViewState();
}

class _DownloadsViewState extends State<DownloadsView> {
  _DownloadFilter _filter = _DownloadFilter.all;

  @override
  void initState() {
    super.initState();
    if (widget.jobsOverride == null && widget.controller.initialized) {
      unawaited(widget.controller.refreshDownloads());
    }
  }

  static bool _isActive(UiDownloadJob job) =>
      job.state == 'queued' || job.state == 'downloading';

  static String _localizedState(String state) {
    return switch (state) {
      'queued' => t('Queued'),
      'downloading' => t('Downloading'),
      'done' => t('Done'),
      'failed' => t('Failed'),
      'cancelled' => t('Cancelled'),
      _ => state,
    };
  }

  Future<void> _copyError(String error) async {
    await Clipboard.setData(ClipboardData(text: error));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(t('Error copied')),
        behavior: SnackBarBehavior.floating,
        width: 240,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final jobs = widget.jobsOverride ?? ctrl.downloads;
        final reviews = widget.reviewsOverride ?? ctrl.tagReviews;
        final activeCount = jobs.where(_isActive).length;
        final failedCount = jobs.where((j) => j.state == 'failed').length;
        final doneCount = jobs.where((j) => j.state == 'done').length;
        final hasFinished = jobs.any((j) => !_isActive(j));

        final filtered = switch (_filter) {
          _DownloadFilter.all => jobs,
          _DownloadFilter.active => jobs.where(_isActive).toList(),
          _DownloadFilter.failed =>
            jobs.where((j) => j.state == 'failed').toList(),
          _DownloadFilter.completed =>
            jobs.where((j) => j.state == 'done').toList(),
        };

        final hPad = widget.compact ? 16.0 : 24.0;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                hPad,
                widget.compact ? 8 : 20,
                hPad,
                12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (!widget.compact) ...[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t('Downloads'),
                                style: AppTheme.displayStyle(
                                  fontSize: 26,
                                  color: AppTheme.editorialPaper,
                                ),
                              ),
                              if (jobs.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                _SummaryLine(
                                  activeCount: activeCount,
                                  failedCount: failedCount,
                                  doneCount: doneCount,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ] else ...[
                        Expanded(
                          child: jobs.isNotEmpty
                              ? _SummaryLine(
                                  activeCount: activeCount,
                                  failedCount: failedCount,
                                  doneCount: doneCount,
                                )
                              : Text(
                                  t('Downloads'),
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.zinc100,
                                  ),
                                ),
                        ),
                      ],
                      if (hasFinished)
                        TextButton.icon(
                          onPressed: ctrl.clearFinishedDownloads,
                          style: TextButton.styleFrom(
                            foregroundColor: AppTheme.zinc300,
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.clear_all_rounded, size: 16),
                          label: Text(t('Clear finished')),
                        ),
                      IconButton(
                        tooltip: t('Refresh'),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          AppIcons.refresh,
                          size: 18,
                          color: AppTheme.zinc400,
                        ),
                        onPressed: ctrl.refreshDownloads,
                      ),
                    ],
                  ),
                  if (jobs.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _FilterChip(
                            label: '${t('All')} (${jobs.length})',
                            selected: _filter == _DownloadFilter.all,
                            onTap: () =>
                                setState(() => _filter = _DownloadFilter.all),
                          ),
                          const SizedBox(width: 8),
                          _FilterChip(
                            label: '${t('Active')} ($activeCount)',
                            selected: _filter == _DownloadFilter.active,
                            onTap: () => setState(
                              () => _filter = _DownloadFilter.active,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterChip(
                            label: '${t('Failed')} ($failedCount)',
                            selected: _filter == _DownloadFilter.failed,
                            danger: failedCount > 0,
                            onTap: () => setState(
                              () => _filter = _DownloadFilter.failed,
                            ),
                          ),
                          const SizedBox(width: 8),
                          _FilterChip(
                            label: '${t('Completed')} ($doneCount)',
                            selected: _filter == _DownloadFilter.completed,
                            onTap: () => setState(
                              () => _filter = _DownloadFilter.completed,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (reviews.isNotEmpty)
              _TagReviewSection(
                reviews: reviews,
                hPad: hPad,
                compact: widget.compact,
                onReview: (item) => _openReview(item),
                onDismiss: ctrl.dismissTagReview,
              ),
            const Divider(height: 1, thickness: 1, color: AppTheme.hairline),
            Expanded(
              child: filtered.isEmpty
                  ? _buildEmptyState(jobs.isEmpty)
                  : SmoothScrollWrapper(
                      builder: (context, scrollController) => Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 820),
                          child: ListView.separated(
                            controller: scrollController,
                            padding: EdgeInsets.fromLTRB(
                              hPad,
                              14,
                              hPad,
                              widget.compact ? 140 : 32,
                            ),
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, index) {
                              final job = filtered[index];
                              return _DownloadRowCard(
                                job: job,
                                stateLabel: _localizedState(job.state),
                                onCancel: () => ctrl.cancelDownload(job.id),
                                onCopyError: job.error != null &&
                                        job.error!.trim().isNotEmpty
                                    ? () => _copyError(job.error!)
                                    : null,
                              );
                            },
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

  Future<void> _openReview(UiTagReviewItem item) async {
    final ctrl = widget.controller;
    final row = UiTrackRow(
      id: item.trackId,
      title: item.title,
      artist: item.artist,
      album: '',
      albumId: null,
      trackNo: null,
      discNo: null,
      year: null,
      durationMs: null,
      path: item.path,
      cover: null,
      plays: 0,
    );
    await showTrackMetadataMatchDialog(context, ctrl, row);
    await ctrl.refreshTagReviews();
  }

  Widget _buildEmptyState(bool noJobsAtAll) {
    final msg = noJobsAtAll
        ? t('Active and recent downloads appear here.')
        : switch (_filter) {
            _DownloadFilter.active => t('No active downloads.'),
            _DownloadFilter.failed => t('No failed downloads.'),
            _DownloadFilter.completed => t('No completed downloads.'),
            _DownloadFilter.all => t('Active and recent downloads appear here.'),
          };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              AppIcons.download,
              size: 36,
              color: AppTheme.zinc600,
            ),
            const SizedBox(height: 12),
            Text(
              msg,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13.5,
                color: AppTheme.zinc400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Downloaded tracks whose metadata match was only medium confidence.
/// Each row opens the regular metadata dialog for a one-click confirmation.
class _TagReviewSection extends StatelessWidget {
  const _TagReviewSection({
    required this.reviews,
    required this.hPad,
    required this.compact,
    required this.onReview,
    required this.onDismiss,
  });

  final List<UiTagReviewItem> reviews;
  final double hPad;
  final bool compact;
  final ValueChanged<UiTagReviewItem> onReview;
  final ValueChanged<int> onDismiss;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.zinc900,
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          border: Border.all(color: AppTheme.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.tune_rounded,
                  size: 16,
                  color: AppTheme.accent400,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${t('Review tags')} (${reviews.length})',
                    style: AppTheme.monoStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.accent400,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < reviews.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _TagReviewRow(
                item: reviews[i],
                onReview: () => onReview(reviews[i]),
                onDismiss: () => onDismiss(reviews[i].trackId),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TagReviewRow extends StatelessWidget {
  const _TagReviewRow({
    required this.item,
    required this.onReview,
    required this.onDismiss,
  });

  final UiTagReviewItem item;
  final VoidCallback onReview;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final current = item.artist.trim().isEmpty
        ? item.title
        : '${item.title} — ${item.artist}';
    final suggested = item.suggestedArtist.trim().isEmpty
        ? item.suggestedTitle
        : '${item.suggestedTitle} — ${item.suggestedArtist}';
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                current,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.zinc100,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '→ $suggested',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${item.score}%',
          style: AppTheme.monoStyle(fontSize: 11, color: AppTheme.zinc400),
        ),
        const SizedBox(width: 4),
        TextButton(
          onPressed: onReview,
          style: TextButton.styleFrom(
            foregroundColor: AppTheme.accent400,
            visualDensity: VisualDensity.compact,
          ),
          child: Text(t('Review')),
        ),
        IconButton(
          tooltip: t('Dismiss'),
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.close_rounded, size: 16, color: AppTheme.zinc400),
          onPressed: onDismiss,
        ),
      ],
    );
  }
}

class _SummaryLine extends StatelessWidget {
  const _SummaryLine({
    required this.activeCount,
    required this.failedCount,
    required this.doneCount,
  });

  final int activeCount;
  final int failedCount;
  final int doneCount;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 4,
      children: [
        if (activeCount > 0)
          Text(
            t('{n} active', {'n': activeCount}),
            style: AppTheme.monoStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppTheme.accent400,
            ),
          ),
        if (failedCount > 0)
          Text(
            t('{n} failed', {'n': failedCount}),
            style: AppTheme.monoStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppTheme.danger,
            ),
          ),
        if (doneCount > 0)
          Text(
            t('{n} done', {'n': doneCount}),
            style: AppTheme.monoStyle(
              fontSize: 11.5,
              color: AppTheme.zinc400,
            ),
          ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final borderColor = selected
        ? (danger ? AppTheme.danger : AppTheme.accent500)
        : (danger ? AppTheme.danger.withAlpha(110) : AppTheme.zinc800);
    final bgColor = selected
        ? (danger ? AppTheme.danger.withAlpha(36) : AppTheme.accentMuted)
        : AppTheme.zinc900;
    final textColor = selected
        ? (danger ? AppTheme.danger : AppTheme.accent400)
        : (danger ? AppTheme.danger : AppTheme.zinc300);

    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(color: borderColor),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: textColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _DownloadRowCard extends StatelessWidget {
  const _DownloadRowCard({
    required this.job,
    required this.stateLabel,
    required this.onCancel,
    this.onCopyError,
  });

  final UiDownloadJob job;
  final String stateLabel;
  final VoidCallback onCancel;
  final VoidCallback? onCopyError;

  @override
  Widget build(BuildContext context) {
    final isActive = job.state == 'queued' || job.state == 'downloading';
    final isFailed = job.state == 'failed';
    final total = job.totalTracks;
    final fraction =
        total > 0 ? (job.doneTracks / total).clamp(0.0, 1.0) : null;
    final stateColor = switch (job.state) {
      'done' => AppTheme.statusOk,
      'failed' => AppTheme.danger,
      'cancelled' => AppTheme.zinc500,
      _ => AppTheme.accent400,
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(
          color: isFailed
              ? AppTheme.danger.withAlpha(120)
              : AppTheme.zinc800,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              CoverArt(
                path: job.cover,
                size: 42,
                borderRadius: AppTheme.radiusXs,
                iconSize: 18,
                fallbackIcon: AppIcons.download,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    if (job.artist.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        job.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppTheme.zinc950,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  border: Border.all(color: stateColor.withAlpha(90)),
                ),
                child: Text(
                  total > 1
                      ? '$stateLabel (${job.doneTracks}/$total)'
                      : stateLabel,
                  style: AppTheme.monoStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: stateColor,
                  ),
                ),
              ),
              if (isActive) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: t('Cancel'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    AppIcons.close,
                    size: 16,
                    color: AppTheme.zinc400,
                  ),
                  onPressed: onCancel,
                ),
              ],
            ],
          ),
          if (isActive) ...[
            if (job.currentTrack != null && job.currentTrack!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                job.currentTrack!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.zinc400,
                ),
              ),
            ],
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              child: LinearProgressIndicator(
                minHeight: 4,
                value: job.state == 'downloading' && total > 1
                    ? fraction
                    : null,
                backgroundColor: AppTheme.zinc950,
                color: AppTheme.accent500,
              ),
            ),
          ] else if (isFailed &&
              job.error != null &&
              job.error!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              decoration: BoxDecoration(
                color: AppTheme.danger.withAlpha(18),
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: AppTheme.danger.withAlpha(75)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(
                      AppIcons.warning,
                      size: 15,
                      color: AppTheme.danger,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      job.error!.trim(),
                      style: AppTheme.monoStyle(
                        fontSize: 11.5,
                        color: AppTheme.danger,
                      ),
                    ),
                  ),
                  if (onCopyError != null)
                    IconButton(
                      tooltip: t('Copy error'),
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 28, minHeight: 28),
                      icon: const Icon(
                        Icons.copy_rounded,
                        size: 14,
                        color: AppTheme.zinc300,
                      ),
                      onPressed: onCopyError,
                    ),
                ],
              ),
            ),
          ] else if (job.state == 'done' &&
              job.outputDir != null &&
              job.outputDir!.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              job.outputDir!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.monoStyle(
                fontSize: 11,
                color: AppTheme.zinc500,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
