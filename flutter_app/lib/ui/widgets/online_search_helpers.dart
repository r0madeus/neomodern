import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/online_album_dialog.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';

enum SearchFilter { all, songs, albums, artists, playlists, podcasts }

/// Returns true when an online album/collection item is a playlist (Deezer or
/// YouTube playlist) rather than a studio album.
bool isOnlinePlaylist(UiOnlineAlbum album) {
  return album.id.startsWith('deezer-playlist:') ||
      album.id.startsWith('spotify-playlist:') ||
      album.id.startsWith('ytpl:');
}

/// Folds Turkish and common Latin diacritics to lowercase ASCII for local
/// playlist search matching.
String foldTurkishSearch(String input) {
  final sb = StringBuffer();
  for (final rune in input.runes) {
    final ch = String.fromCharCode(rune);
    switch (ch) {
      case 'İ' || 'I' || 'ı' || 'i' || 'Í' || 'Ì' || 'Î' || 'Ï' || 'í' || 'ì' || 'î' || 'ï':
        sb.write('i');
      case 'Ş' || 'ş' || 'Ś' || 'ś' || 'Š' || 'š':
        sb.write('s');
      case 'Ğ' || 'ğ':
        sb.write('g');
      case 'Ü' || 'ü' || 'Ú' || 'Ù' || 'Û' || 'ú' || 'ù' || 'û':
        sb.write('u');
      case 'Ö' || 'ö' || 'Ó' || 'Ò' || 'Ô' || 'Õ' || 'ó' || 'ò' || 'ô' || 'õ':
        sb.write('o');
      case 'Ç' || 'ç' || 'Ć' || 'ć' || 'Č' || 'č':
        sb.write('c');
      case 'Á' || 'À' || 'Â' || 'Ä' || 'Ã' || 'Å' || 'á' || 'à' || 'â' || 'ä' || 'ã' || 'å':
        sb.write('a');
      case 'É' || 'È' || 'Ê' || 'Ë' || 'é' || 'è' || 'ê' || 'ë':
        sb.write('e');
      case 'Ñ' || 'ñ':
        sb.write('n');
      default:
        sb.write(ch.toLowerCase());
    }
  }
  return sb.toString();
}

/// Filters and relevance-ranks local playlists against [query] with Turkish
/// case and diacritic folding.
List<UiPlaylistInfo> filterLocalPlaylists(
  List<UiPlaylistInfo> playlists,
  String query,
) {
  final trimmed = query.trim();
  if (trimmed.isEmpty || playlists.isEmpty) return const [];
  final foldedQuery = foldTurkishSearch(trimmed);
  final tokens = foldedQuery
      .split(RegExp(r'\s+'))
      .where((tok) => tok.isNotEmpty)
      .toList();
  if (tokens.isEmpty) return const [];

  final matches = <(int, UiPlaylistInfo)>[];
  for (final pl in playlists) {
    final name = foldTurkishSearch(pl.name);
    if (!tokens.every(name.contains)) continue;
    final rank = name == foldedQuery
        ? 0
        : name.startsWith(foldedQuery)
            ? 1
            : 2;
    matches.add((rank, pl));
  }
  matches.sort((a, b) {
    final cmp = a.$1.compareTo(b.$1);
    if (cmp != 0) return cmp;
    return a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
  });
  return [for (final m in matches) m.$2];
}

/// Spotify-style filter chip bar (`All · Songs · Albums · Artists · Playlists`)
/// shared by Desktop `SearchView` and Mobile `_SearchTab`.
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
      (SearchFilter.playlists, t('Playlists')),
      (SearchFilter.podcasts, t('Podcasts')),
    ];
    return Padding(
      padding: padding,
      child: DesktopHorizontalScroll(
        wheelScrollsHorizontally: true,
        showArrows: false,
        showScrollbar: false,
        builder: (context, chipCtrl) => SingleChildScrollView(
          controller: chipCtrl,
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
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(
              color: selected ? AppTheme.accent500 : AppTheme.hairline,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? AppTheme.zinc950 : AppTheme.zinc200,
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact horizontal autocomplete suggestion tabs shown below the search bar.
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
        height: 30,
        child: DesktopHorizontalScroll(
          wheelScrollsHorizontally: true,
          showArrows: false,
          showScrollbar: false,
          builder: (context, sugCtrl) => ListView.separated(
            controller: sugCtrl,
            scrollDirection: Axis.horizontal,
            itemCount: suggestions.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final text = suggestions[i];
              return Material(
                color: AppTheme.zinc900,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  onTap: () => onSelect(text),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      border: Border.all(color: AppTheme.hairline),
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
          child: DesktopHorizontalScroll(
            builder: (context, shelfCtrl) => ListView.separated(
              controller: shelfCtrl,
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
        color: AppTheme.accent500.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(color: AppTheme.hairlineStrong),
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
