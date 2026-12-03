import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/online_album_dialog.dart';

enum SearchFilter { all, songs, albums, artists }

/// Spotify-style filter chip bar (`All · Songs · Albums · Artists`) shared by
/// Desktop `SearchView` and Mobile `_SearchTab`.
class SearchFilterBar extends StatelessWidget {
  const SearchFilterBar({
    super.key,
    required this.selected,
    required this.onChanged,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 10),
  });

  final SearchFilter selected;
  final ValueChanged<SearchFilter> onChanged;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final entries = <(SearchFilter, String)>[
      (SearchFilter.all, t('All')),
      (SearchFilter.songs, t('Songs')),
      (SearchFilter.albums, t('Albums')),
      (SearchFilter.artists, t('Artists')),
    ];
    return Padding(
      padding: padding,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < entries.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              _FilterPill(
                label: entries[i].$2,
                selected: selected == entries[i].$1,
                onTap: () => onChanged(entries[i].$1),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppTheme.accent500 : AppTheme.zinc900,
      borderRadius: BorderRadius.circular(9999),
      child: InkWell(
        borderRadius: BorderRadius.circular(9999),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9999),
            border: Border.all(
              color: selected ? AppTheme.accent500 : AppTheme.zinc800,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: selected ? AppTheme.zinc950 : AppTheme.zinc200,
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact horizontal autocomplete suggestion pills shown below the search bar.
class SearchSuggestionsBar extends StatelessWidget {
  const SearchSuggestionsBar({
    super.key,
    required this.suggestions,
    required this.onSelect,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });

  final List<String> suggestions;
  final ValueChanged<String> onSelect;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (suggestions.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: SizedBox(
        height: 32,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: suggestions.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (context, i) {
            final text = suggestions[i];
            return Material(
              color: AppTheme.zinc900,
              borderRadius: BorderRadius.circular(9999),
              child: InkWell(
                borderRadius: BorderRadius.circular(9999),
                onTap: () => onSelect(text),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(9999),
                    border: Border.all(color: AppTheme.zinc800),
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        AppIcons.search,
                        size: 12.5,
                        color: AppTheme.zinc400,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        text,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc200,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Circular avatar shelf for online artist results; tapping opens the artist
/// profile where bio, portrait, and persistent online albums load automatically.
class OnlineArtistsShelf extends StatelessWidget {
  const OnlineArtistsShelf({
    super.key,
    required this.artists,
    required this.onOpenArtist,
    this.horizontalPadding = 16,
  });

  final List<UiOnlineArtist> artists;
  final ValueChanged<String> onOpenArtist;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    if (artists.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            4,
            horizontalPadding,
            8,
          ),
          child: Text(
            t('Online Artists'),
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppTheme.zinc200,
            ),
          ),
        ),
        SizedBox(
          height: 126,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            itemCount: artists.length,
            separatorBuilder: (_, _) => const SizedBox(width: 14),
            itemBuilder: (context, i) {
              final artist = artists[i];
              return GestureDetector(
                onTap: () => onOpenArtist(artist.name),
                child: SizedBox(
                  width: 88,
                  child: Column(
                    children: [
                      ClipOval(
                        child: OnlineCoverArt(
                          coverUrl: artist.imageUrl,
                          coverPath: artist.image,
                          size: 82,
                          borderRadius: 41,
                          iconSize: 28,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        artist.name,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.zinc100,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

/// Subtle badge indicating an online search track is already in the local library.
class InLibraryBadge extends StatelessWidget {
  const InLibraryBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppTheme.accent500.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppTheme.accent500.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.check_rounded,
            size: 11,
            color: AppTheme.accent400,
          ),
          const SizedBox(width: 3),
          Text(
            t('In Library'),
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: AppTheme.accent400,
            ),
          ),
        ],
      ),
    );
  }
}
