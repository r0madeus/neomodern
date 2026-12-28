import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/podcasts_view.dart';

/// Spotify-style Podcasts shelves for the Home screen: resumable episodes,
/// latest episodes across followed shows, and the followed show grid.
class PodcastHomeSection extends StatelessWidget {
  const PodcastHomeSection({
    super.key,
    required this.controller,
    required this.onOpenPodcasts,
    required this.onOpenPodcastShow,
    this.mobile = false,
  });

  final PlayerController controller;
  final VoidCallback? onOpenPodcasts;
  final ValueChanged<PlatformInt64>? onOpenPodcastShow;
  final bool mobile;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller;
    final continueEpisodes = ctrl.podcastContinue;
    final latest = ctrl.podcastLatest;
    final shows = ctrl.podcastShows;
    if (continueEpisodes.isEmpty && latest.isEmpty && shows.isEmpty) {
      return const SizedBox.shrink();
    }
    final edge = mobile ? 16.0 : 0.0;
    final episodeCardW = mobile ? 292.0 : 340.0;
    final latestCardW = mobile ? 142.0 : 156.0;
    final showCardW = mobile ? 136.0 : 156.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (continueEpisodes.isNotEmpty) ...[
          if (mobile) const SizedBox(height: 20),
          _HomeSectionBar(
            title: t('Continue listening'),
            padding: EdgeInsets.symmetric(horizontal: edge),
            onSeeAll: onOpenPodcasts,
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 104,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: edge),
              itemCount: continueEpisodes.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) => _ContinueCard(
                controller: ctrl,
                episode: continueEpisodes[index],
                width: episodeCardW,
                onPlay: () => unawaited(
                  ctrl.playPodcastEpisode(continueEpisodes[index].id.toInt()),
                ),
                onOpenShow: onOpenPodcastShow == null
                    ? null
                    : () => onOpenPodcastShow!(continueEpisodes[index].feedId),
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
        if (latest.isNotEmpty) ...[
          if (mobile) const SizedBox(height: 20),
          _HomeSectionBar(
            title: t('Latest episodes'),
            padding: EdgeInsets.symmetric(horizontal: edge),
            onSeeAll: onOpenPodcasts,
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: latestCardW + 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: edge),
              itemCount: latest.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) => _EpisodeCard(
                controller: ctrl,
                episode: latest[index],
                width: latestCardW,
                onTap: () => unawaited(
                  ctrl.playPodcastEpisode(latest[index].id.toInt()),
                ),
                onOpenShow: onOpenPodcastShow == null
                    ? null
                    : () => onOpenPodcastShow!(latest[index].feedId),
              ),
            ),
          ),
          const SizedBox(height: 24),
        ],
        if (shows.isNotEmpty) ...[
          if (mobile) const SizedBox(height: 20),
          _HomeSectionBar(
            title: t('Your shows'),
            padding: EdgeInsets.symmetric(horizontal: edge),
            onSeeAll: onOpenPodcasts,
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: showCardW + 58,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: edge),
              itemCount: shows.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                final show = shows[index];
                return _ShowCard(
                  show: show,
                  width: showCardW,
                  onTap: onOpenPodcastShow == null
                      ? null
                      : () => onOpenPodcastShow!(show.id),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _HomeSectionBar extends StatelessWidget {
  const _HomeSectionBar({
    required this.title,
    required this.padding,
    this.onSeeAll,
  });

  final String title;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Container(
        padding: const EdgeInsets.only(bottom: 6),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: AppTheme.hairline)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: AppTheme.displayStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w400,
                  color: AppTheme.editorialPaper,
                  letterSpacing: -0.2,
                ),
              ),
            ),
            if (onSeeAll != null)
              TextButton(
                onPressed: onSeeAll,
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.accent400,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  t('See all'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  const _ContinueCard({
    required this.controller,
    required this.episode,
    required this.width,
    required this.onPlay,
    this.onOpenShow,
  });

  final PlayerController controller;
  final UiPodcastEpisode episode;
  final double width;
  final VoidCallback onPlay;
  final VoidCallback? onOpenShow;

  @override
  Widget build(BuildContext context) {
    final duration = episode.durationMs?.toInt() ?? 0;
    final position = episode.positionMs.toInt();
    final progress = duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0.0;
    return Material(
      color: AppTheme.zinc900.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        onTap: onPlay,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              CoverArt(
                path: episode.feedImagePath,
                size: 80,
                borderRadius: AppTheme.radiusXs,
                iconSize: 26,
                fallbackIcon: AppIcons.podcasts,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      episode.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    const SizedBox(height: 3),
                    GestureDetector(
                      onTap: onOpenShow,
                      child: Text(
                        episode.feedTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.accent400,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 3,
                        backgroundColor: AppTheme.zinc800,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          AppTheme.accent400,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: t('Play'),
                onPressed: onPlay,
                icon: const Icon(
                  AppIcons.play,
                  size: 22,
                  color: AppTheme.editorialPaper,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    required this.controller,
    required this.episode,
    required this.width,
    required this.onTap,
    this.onOpenShow,
  });

  final PlayerController controller;
  final UiPodcastEpisode episode;
  final double width;
  final VoidCallback onTap;
  final VoidCallback? onOpenShow;

  @override
  Widget build(BuildContext context) {
    final date = formatPodcastDate(episode.publishedAt, short: true);
    final duration = formatPodcastDuration(episode.durationMs);
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              GestureDetector(
                onTap: onTap,
                child: CoverArt(
                  path: episode.feedImagePath,
                  size: width,
                  borderRadius: AppTheme.radiusXs,
                  iconSize: 32,
                  fallbackIcon: AppIcons.podcasts,
                ),
              ),
              Positioned(
                right: 6,
                bottom: 6,
                child: Material(
                  color: AppTheme.accent500,
                  shape: const CircleBorder(),
                  elevation: 2,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onTap,
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(
                        AppIcons.play,
                        size: 18,
                        color: AppTheme.zinc950,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            episode.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.22,
              color: AppTheme.zinc100,
            ),
          ),
          const SizedBox(height: 2),
          if (episode.feedTitle.isNotEmpty)
            GestureDetector(
              onTap: onOpenShow,
              child: Text(
                episode.feedTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.accent400,
                ),
              ),
            ),
          if (date.isNotEmpty)
            Text(
              [date, if (duration.isNotEmpty) duration].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppTheme.zinc500),
            ),
        ],
      ),
    );
  }
}

class _ShowCard extends StatelessWidget {
  const _ShowCard({
    required this.show,
    required this.width,
    required this.onTap,
  });

  final UiPodcastFeed show;
  final double width;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CoverArt(
              path: show.imagePath,
              size: width,
              borderRadius: AppTheme.radiusXs,
              iconSize: 30,
              fallbackIcon: AppIcons.podcasts,
            ),
            const SizedBox(height: 8),
            Text(
              show.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc100,
              ),
            ),
            const SizedBox(height: 1),
            Text(
              show.author.isNotEmpty ? show.author : t('Podcast'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, color: AppTheme.zinc400),
            ),
          ],
        ),
      ),
    );
  }
}
