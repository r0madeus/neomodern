import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/state/search_history_store.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/genre_view.dart';
import 'package:neomodern/ui/online_album_dialog.dart';
import 'package:neomodern/ui/podcasts_view.dart';
import 'package:neomodern/ui/widgets/genre_cover_art.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';
import 'package:neomodern/ui/widgets/online_queue_menu.dart';
import 'package:neomodern/ui/widgets/online_search_helpers.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';
import 'package:neomodern/ui/widgets/track_row.dart';

class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.controller,
    required this.onOpenAlbum,
    required this.onOpenArtist,
    this.onOpenPlaylist,
    this.onOpenPodcastShow,
    this.onOpenOnlineSettings,
    this.focusNonce = 0,
    this.externalQuery = '',
    this.externalNonce = 0,
    this.externalPodcastsOnly = false,
    this.onFetchGenres,
    this.onSearchArtists,
    this.onSearchAlbums,
    this.onSearchTracks,
    this.onSearchExternal,
  });

  final PlayerController controller;
  final ValueChanged<PlatformInt64> onOpenAlbum;
  final ValueChanged<String> onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenPlaylist;
  final ValueChanged<PlatformInt64>? onOpenPodcastShow;
  final VoidCallback? onOpenOnlineSettings;
  final int focusNonce;
  final String externalQuery;
  final int externalNonce;
  final bool externalPodcastsOnly;
  final Future<List<UiGenreInfo>> Function()? onFetchGenres;
  final Future<List<UiArtistRow>> Function(String query)? onSearchArtists;
  final Future<List<UiAlbumRow>> Function(String query)? onSearchAlbums;
  final Future<List<UiTrackRow>> Function(String query)? onSearchTracks;
  final Future<List<UiExternalTrack>> Function(
    String providerId,
    String query,
  )? onSearchExternal;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> {
  final TextEditingController _queryCtrl = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;
  Timer? _suggestDebounce;
  Timer? _autoOnlineDebounce;

  List<UiGenreInfo> _genres = const [];
  bool _genresLoaded = false;
  String? _selectedGenre;
  SearchFilter _filter = SearchFilter.all;
  List<String> _suggestions = const [];
  int _suggestEpoch = 0;

  String _debouncedQuery = '';
  String _loadedQuery = '';
  List<UiArtistRow> _artists = const [];
  List<UiAlbumRow> _albums = const [];
  List<UiTrackRow> _tracks = const [];
  List<UiExternalTrack> _externalTracks = const [];
  bool _searchingExternal = false;
  int _searchEpoch = 0;

  String _onlineQuery = '';
  List<UiOnlineArtist> _onlineArtists = const [];
  List<UiOnlineAlbum> _onlineAlbums = const [];
  List<UiOnlineTrack> _onlineTracks = const [];
  bool _searchingOnline = false;
  String? _onlineError;
  int _onlineSearchEpoch = 0;
  final Set<String> _downloadingTrackIds = <String>{};
  int _seenLibraryRevision = 0;

  @override
  void initState() {
    super.initState();
    _seenLibraryRevision = widget.controller.libraryRevision;
    widget.controller.addListener(_onControllerChanged);
    unawaited(SearchHistoryStore.ensureLoaded());
    unawaited(_loadGenres());
    if (widget.focusNonce > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
    final initialExternal = widget.externalQuery.trim();
    if (initialExternal.isNotEmpty) {
      _queryCtrl.value = TextEditingValue(
        text: initialExternal,
        selection: TextSelection.collapsed(offset: initialExternal.length),
      );
      _debouncedQuery = initialExternal;
      if (widget.externalPodcastsOnly) {
        _filter = SearchFilter.podcasts;
      }
      unawaited(_runSearch(initialExternal));
    }
  }

  void _onControllerChanged() {
    final rev = widget.controller.libraryRevision;
    if (rev == _seenLibraryRevision) return;
    _seenLibraryRevision = rev;
    unawaited(_loadGenres());
    final q = _debouncedQuery.trim();
    if (q.isNotEmpty) {
      unawaited(_runSearch(q));
    }
  }

  @override
  void didUpdateWidget(covariant SearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _seenLibraryRevision = widget.controller.libraryRevision;
      widget.controller.addListener(_onControllerChanged);
    }
    if (widget.focusNonce != oldWidget.focusNonce) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
    if (widget.externalNonce != oldWidget.externalNonce) {
      final q = widget.externalQuery.trim();
      _queryCtrl.value = TextEditingValue(
        text: q,
        selection: TextSelection.collapsed(offset: q.length),
      );
      setState(() {
        _selectedGenre = null;
        _debouncedQuery = q;
        if (widget.externalPodcastsOnly) {
          _filter = SearchFilter.podcasts;
        }
      });
      if (q.isNotEmpty) unawaited(_runSearch(q));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _debounce?.cancel();
    _suggestDebounce?.cancel();
    _autoOnlineDebounce?.cancel();
    _queryCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _loadGenres() async {
    if (widget.onFetchGenres == null && !widget.controller.initialized) {
      if (mounted) setState(() => _genresLoaded = true);
      return;
    }
    try {
      final fetcher = widget.onFetchGenres ?? widget.controller.fetchGenres;
      final rows = await fetcher();
      if (!mounted) return;
      setState(() {
        _genres = rows;
        _genresLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _genresLoaded = true);
    }
  }

  void _onQueryChanged(String value) {
    final trimmed = value.trim();
    if (trimmed.isNotEmpty && _selectedGenre != null) {
      _selectedGenre = null;
    }
    setState(() {});
    _debounce?.cancel();
    _suggestDebounce?.cancel();
    _autoOnlineDebounce?.cancel();
    if (trimmed.isEmpty) {
      _searchEpoch++;
      _onlineSearchEpoch++;
      _suggestEpoch++;
      setState(() {
        _debouncedQuery = '';
        _loadedQuery = '';
        _suggestions = const [];
        _filter = SearchFilter.all;
        _artists = const [];
        _albums = const [];
        _tracks = const [];
        _externalTracks = const [];
        _searchingExternal = false;
        _onlineQuery = '';
        _onlineArtists = const [];
        _onlineAlbums = const [];
        _onlineTracks = const [];
        _searchingOnline = false;
        _onlineError = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() => _debouncedQuery = trimmed);
      unawaited(_runSearch(trimmed));
    });
    if (trimmed.length >= 2 && widget.controller.initialized) {
      _suggestDebounce = Timer(const Duration(milliseconds: 240), () {
        if (!mounted) return;
        unawaited(_loadSuggestions(trimmed));
      });
      _autoOnlineDebounce = Timer(const Duration(milliseconds: 520), () {
        if (!mounted) return;
        if (_onlineQuery != trimmed) {
          unawaited(_runOnlineSearch(trimmed));
        }
      });
    }
  }

  Future<void> _loadSuggestions(String query) async {
    final epoch = ++_suggestEpoch;
    final items = await widget.controller.fetchOnlineSuggestions(query);
    if (!mounted || epoch != _suggestEpoch) return;
    setState(() => _suggestions = items);
  }

  void _clearSearch() {
    _queryCtrl.clear();
    _onQueryChanged('');
    _focusNode.requestFocus();
  }

  Future<void> _runOnlineSearch([String? explicitQuery]) async {
    final query = (explicitQuery ?? _queryCtrl.text).trim();
    if (query.isEmpty) return;
    _autoOnlineDebounce?.cancel();
    unawaited(SearchHistoryStore.add(query));
    final epoch = ++_onlineSearchEpoch;
    setState(() {
      _onlineQuery = query;
      _searchingOnline = true;
      _onlineError = null;
    });
    try {
      final result = await widget.controller.searchOnline(query);
      if (!mounted || epoch != _onlineSearchEpoch) return;
      setState(() {
        _onlineArtists = result.artists;
        _onlineAlbums = result.albums;
        _onlineTracks = result.tracks;
        _searchingOnline = false;
      });
    } catch (e) {
      if (!mounted || epoch != _onlineSearchEpoch) return;
      setState(() {
        _onlineArtists = const [];
        _onlineAlbums = const [];
        _onlineTracks = const [];
        _onlineError = e.toString();
        _searchingOnline = false;
      });
    }
  }

  Future<void> _downloadOnlineTrack(UiOnlineTrack track) async {
    if (_downloadingTrackIds.contains(track.id)) return;
    setState(() => _downloadingTrackIds.add(track.id));
    final job = await widget.controller.downloadOnlineTrack(track);
    if (!mounted) return;
    setState(() => _downloadingTrackIds.remove(track.id));
    showOnlineDownloadSnackBar(
      context,
      queued: job != null,
      label: track.title,
      error: widget.controller.lastError,
    );
  }

  Future<void> _runSearch(String query) async {
    final epoch = ++_searchEpoch;
    final ctrl = widget.controller;
    final hasCustomLocal = widget.onSearchArtists != null ||
        widget.onSearchAlbums != null ||
        widget.onSearchTracks != null;

    if (!ctrl.initialized && !hasCustomLocal) {
      setState(() {
        _loadedQuery = query;
        _artists = const [];
        _albums = const [];
        _tracks = const [];
        _externalTracks = const [];
      });
      return;
    }

    try {
      final artistsFut = (widget.onSearchArtists ??
              (q) => ctrl.searchArtists(q, limit: 12))(query)
          .catchError((_) => const <UiArtistRow>[]);
      final albumsFut = (widget.onSearchAlbums ??
              (q) => ctrl.searchAlbums(q, limit: 12))(query)
          .catchError((_) => const <UiAlbumRow>[]);
      final tracksFut = (widget.onSearchTracks ??
              (q) => ctrl.searchTracks(q, limit: 25))(query)
          .catchError((_) => const <UiTrackRow>[]);

      final results = await Future.wait([artistsFut, albumsFut, tracksFut]);
      if (!mounted || epoch != _searchEpoch) return;
      setState(() {
        _artists = results[0] as List<UiArtistRow>;
        _albums = results[1] as List<UiAlbumRow>;
        _tracks = results[2] as List<UiTrackRow>;
        _loadedQuery = query;
      });
      if (_artists.isNotEmpty || _albums.isNotEmpty || _tracks.isNotEmpty) {
        unawaited(SearchHistoryStore.add(query));
      }
    } catch (_) {}

    final enabledProviders = ctrl.enabledSourceProviders;
    if (enabledProviders.isEmpty && widget.onSearchExternal == null) {
      return;
    }

    if (mounted && epoch == _searchEpoch) {
      setState(() => _searchingExternal = true);
    }
    try {
      final extLists = await Future.wait([
        for (final p in enabledProviders)
          (widget.onSearchExternal ??
                  (pid, q) => ctrl.searchExternalSource(pid, q, limit: 15))(
                p.id,
                query,
              )
              .catchError((_) => const <UiExternalTrack>[]),
      ]);
      if (!mounted || epoch != _searchEpoch) return;
      final merged = <UiExternalTrack>[
        for (final list in extLists) ...list,
      ];
      setState(() {
        _externalTracks = merged;
        _searchingExternal = false;
      });
    } catch (_) {
      if (!mounted || epoch != _searchEpoch) return;
      setState(() => _searchingExternal = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = _queryCtrl.text.trim();
    final ctrl = widget.controller;

    if (trimmed.isEmpty && _selectedGenre != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSearchHeader(),
          Expanded(
            child: GenreView(
              name: _selectedGenre!,
              controller: ctrl,
              onBack: () => setState(() => _selectedGenre = null),
              onOpenAlbum: widget.onOpenAlbum,
              onOpenArtist: widget.onOpenArtist,
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSearchHeader(),
        if (trimmed.isNotEmpty) ...[
          SearchSuggestionsBar(
            suggestions: _suggestions,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            onSelect: (q) {
              _applyHistoryQuery(q);
              unawaited(_runOnlineSearch(q));
            },
          ),
          SearchFilterBar(
            selected: _filter,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
            onChanged: (f) => setState(() => _filter = f),
          ),
        ],
        Expanded(
          child: trimmed.isEmpty
              ? _buildBrowseView()
              : _buildResultsView(ctrl, trimmed),
        ),
      ],
    );
  }

  Widget _buildSearchHeader() {
    final hasText = _queryCtrl.text.isNotEmpty;
    final trimmed = _queryCtrl.text.trim();
    final canSearchOnline = trimmed.isNotEmpty && !_searchingOnline;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 14),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 40,
              decoration: BoxDecoration(
                color: AppTheme.zinc900,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(
                  color: _focusNode.hasFocus
                      ? AppTheme.accent500
                      : AppTheme.zinc800,
                ),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  const Icon(
                    AppIcons.search,
                    size: 18,
                    color: AppTheme.zinc400,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _queryCtrl,
                      focusNode: _focusNode,
                      onChanged: _onQueryChanged,
                      onSubmitted: (_) => unawaited(_runOnlineSearch()),
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: AppTheme.zinc100,
                      ),
                      decoration: InputDecoration(
                        hintText: t('Search songs, artists, albums, podcasts...'),
                        hintStyle: const TextStyle(
                          fontSize: 13.5,
                          color: AppTheme.zinc500,
                        ),
                        filled: false,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                        ),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                    ),
                  ),
                  if (hasText)
                    IconButton(
                      tooltip: t('Clear search'),
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(
                        AppIcons.close,
                        size: 16,
                        color: AppTheme.zinc400,
                      ),
                      onPressed: _clearSearch,
                    )
                  else
                    Container(
                      margin: const EdgeInsets.only(right: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.zinc800.withValues(alpha: 0.70),
                        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                        border: Border.all(color: AppTheme.zinc700),
                      ),
                      child: const Text(
                        'Ctrl K',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w500,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            height: 40,
            child: FilledButton.icon(
              onPressed: canSearchOnline
                  ? () => unawaited(_runOnlineSearch(trimmed))
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.accent500,
                foregroundColor: AppTheme.zinc950,
                disabledBackgroundColor: AppTheme.zinc900,
                disabledForegroundColor: AppTheme.zinc600,
                shape: const StadiumBorder(),
                side: BorderSide(
                  color: canSearchOnline
                      ? Colors.transparent
                      : AppTheme.zinc800,
                ),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              icon: _searchingOnline
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.zinc400,
                      ),
                    )
                  : const Icon(AppIcons.explore, size: 17),
              label: Text(
                _searchingOnline ? t('Searching...') : t('Search online'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _applyHistoryQuery(String query) {
    _debounce?.cancel();
    _queryCtrl.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    setState(() {
      _selectedGenre = null;
      _debouncedQuery = query;
    });
    unawaited(_runSearch(query));
  }

  Widget _buildRecentSearchesSection() {
    return ValueListenableBuilder<List<String>>(
      valueListenable: SearchHistoryStore.items,
      builder: (context, history, _) {
        if (history.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('Recent searches'),
                      style: AppTheme.displayStyle(
                        fontSize: 18,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => unawaited(SearchHistoryStore.clear()),
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.zinc400,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      t('Clear'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final q in history)
                    Container(
                      decoration: BoxDecoration(
                        color: AppTheme.zinc900,
                        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                        border: Border.all(color: AppTheme.zinc800),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          InkWell(
                            borderRadius: const BorderRadius.horizontal(
                              left: Radius.circular(9999),
                            ),
                            onTap: () => _applyHistoryQuery(q),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    AppIcons.search,
                                    size: 13.5,
                                    color: AppTheme.zinc400,
                                  ),
                                  const SizedBox(width: 6),
                                  ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 220,
                                    ),
                                    child: Text(
                                      q,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        color: AppTheme.zinc100,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          InkWell(
                            borderRadius: const BorderRadius.horizontal(
                              right: Radius.circular(9999),
                            ),
                            onTap: () =>
                                unawaited(SearchHistoryStore.remove(q)),
                            child: Tooltip(
                              message: t('Remove from history'),
                              child: const Padding(
                                padding: EdgeInsets.fromLTRB(4, 6, 10, 6),
                                child: Icon(
                                  AppIcons.close,
                                  size: 13,
                                  color: AppTheme.zinc500,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBrowseView() {
    if (!_genresLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_genres.isEmpty) {
      return ValueListenableBuilder<List<String>>(
        valueListenable: SearchHistoryStore.items,
        builder: (context, history, _) {
          if (history.isNotEmpty) {
            return SmoothScrollWrapper(
              builder: (context, scrollController) => ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 32),
                children: [_buildRecentSearchesSection()],
              ),
            );
          }
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppTheme.zinc800.withValues(alpha: 0.70),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      AppIcons.search,
                      size: 28,
                      color: AppTheme.zinc400,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    t('Search your library'),
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.zinc100,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    t('Type to search your local library.'),
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }

    return SmoothScrollWrapper(
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 32),
        children: [
          _buildRecentSearchesSection(),
          Text(
            t('Browse all'),
            style: AppTheme.displayStyle(
              fontSize: 22,
              color: AppTheme.editorialPaper,
            ),
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final cols = w >= 1060
                  ? 4
                  : w >= 740
                      ? 3
                      : w >= 480
                          ? 2
                          : 1;
              return GridView.builder(
                padding: EdgeInsets.zero,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  mainAxisExtent: 108,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                ),
                itemCount: _genres.length,
                itemBuilder: (context, index) {
                  final genre = _genres[index];
                  return GenreBrowseCard(
                    name: genre.name,
                    subtitle: genre.trackCount == 1
                        ? t('{n} track', {'n': genre.trackCount})
                        : t('{n} tracks', {'n': genre.trackCount}),
                    coverPath: genre.coverPath,
                    onTap: () => setState(() => _selectedGenre = genre.name),
                  );
                },
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildResultsView(PlayerController ctrl, String trimmed) {
    final matchingPlaylists = filterLocalPlaylists(ctrl.playlists, trimmed);
    final showArtists =
        _filter == SearchFilter.all || _filter == SearchFilter.artists;
    final showAlbums =
        _filter == SearchFilter.all || _filter == SearchFilter.albums;
    final showPlaylists =
        _filter == SearchFilter.all || _filter == SearchFilter.playlists;
    final showSongs =
        _filter == SearchFilter.all || _filter == SearchFilter.songs;

    final hasVisibleLocal = (showArtists && _artists.isNotEmpty) ||
        (showAlbums && _albums.isNotEmpty) ||
        (showPlaylists && matchingPlaylists.isNotEmpty) ||
        (showSongs && _tracks.isNotEmpty);
    final doneLocal =
        _loadedQuery == _debouncedQuery && _debouncedQuery == trimmed;
    final activePath = ctrl.snapshot.current?.path;

    return SmoothScrollWrapper(
      builder: (context, scrollController) => ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 32),
        children: [
          if (_filter != SearchFilter.podcasts) ...[
          Text(
            t('In your library').toUpperCase(),
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.9,
              color: AppTheme.zinc400,
            ),
          ),
          const SizedBox(height: 12),
          if (!hasVisibleLocal && doneLocal)
            Text(
              t('No matches in your library.'),
              style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc400),
            ),
          if (showArtists && _artists.isNotEmpty) ...[
            Text(
              t('Artists'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 176,
              child: DesktopHorizontalScroll(
                builder: (context, shelfCtrl) => ListView.separated(
                  controller: shelfCtrl,
                  scrollDirection: Axis.horizontal,
                  itemCount: _artists.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final artist = _artists[index];
                    return _SearchArtistCard(
                      artist: artist,
                      onTap: () => widget.onOpenArtist(artist.name),
                      onPlay: () => ctrl.playArtist(artist.name),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 22),
          ],
          if (showAlbums && _albums.isNotEmpty) ...[
            Text(
              t('Albums'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final cols = w >= 1000
                    ? 6
                    : w >= 800
                        ? 5
                        : w >= 600
                            ? 4
                            : w >= 420
                                ? 3
                                : 2;
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    childAspectRatio: 0.76,
                    crossAxisSpacing: 14,
                    mainAxisSpacing: 14,
                  ),
                  itemCount: _albums.length,
                  itemBuilder: (context, index) {
                    final album = _albums[index];
                    return _SearchAlbumCard(
                      album: album,
                      onTap: () => widget.onOpenAlbum(album.id),
                      onPlay: () => ctrl.playAlbum(album.id, 0),
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 22),
          ],
          if (showPlaylists && matchingPlaylists.isNotEmpty) ...[
            Text(
              t('Playlists'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 196,
              child: DesktopHorizontalScroll(
                builder: (context, shelfCtrl) => ListView.separated(
                  controller: shelfCtrl,
                  scrollDirection: Axis.horizontal,
                  itemCount: matchingPlaylists.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final pl = matchingPlaylists[index];
                    return _SearchPlaylistCard(
                      playlist: pl,
                      onTap: () => widget.onOpenPlaylist?.call(pl.id),
                      onPlay: () => ctrl.playPlaylist(pl.id, 0),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 22),
          ],
          if (showSongs && _tracks.isNotEmpty) ...[
            Text(
              t('Songs'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < _tracks.length; i++)
              SizedBox(
                height: 56,
                child: DesktopTrackRow(
                  indexLabel: '${i + 1}',
                  track: _tracks[i],
                  controller: ctrl,
                  isActive: activePath == _tracks[i].path,
                  horizontalPadding: 10,
                  numberColumnWidth: 36,
                  onTap: () => ctrl.playTracks(
                    _tracks.map((tr) => tr.path).toList(),
                    i,
                  ),
                  onPlay: () => ctrl.playTracks(
                    _tracks.map((tr) => tr.path).toList(),
                    i,
                  ),
                  onOpenArtist: widget.onOpenArtist,
                  onOpenAlbum: widget.onOpenAlbum,
                ),
              ),
          ],
          if (showSongs &&
              (ctrl.hasEnabledSourceProviders ||
                  _externalTracks.isNotEmpty ||
                  _searchingExternal)) ...[
            const SizedBox(height: 28),
            Text(
              t('External Sources').toUpperCase(),
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.9,
                color: AppTheme.zinc400,
              ),
            ),
            const SizedBox(height: 10),
            if (_searchingExternal)
              Text(
                t('Searching...'),
                style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
              )
            else if (_externalTracks.isEmpty)
              Text(
                t('No matching tracks found.'),
                style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
              )
            else
              for (final tr in _externalTracks)
                ListTile(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  leading: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: AppTheme.zinc900,
                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      border: Border.all(color: AppTheme.zinc800),
                    ),
                    child: const Icon(
                      AppIcons.songs,
                      size: 20,
                      color: AppTheme.accent400,
                    ),
                  ),
                  title: Text(
                    tr.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: AppTheme.zinc100,
                    ),
                  ),
                  subtitle: Text(
                    tr.album != null && tr.album!.isNotEmpty
                        ? '${tr.artist} · ${tr.album}'
                        : tr.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.zinc400,
                    ),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (tr.durationMs != null)
                        Text(
                          formatDurationMs(tr.durationMs),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: t('Play'),
                        icon: const Icon(
                          AppIcons.play,
                          color: AppTheme.accent400,
                        ),
                        onPressed: () => ctrl.playExternalTrack(tr),
                      ),
                      OnlineTrackQueueMenu.external(
                        controller: ctrl,
                        track: tr,
                      ),
                    ],
                  ),
                  onTap: () => ctrl.playExternalTrack(tr),
                ),
          ],
          ],
          if (_filter == SearchFilter.all ||
              _filter == SearchFilter.podcasts)
            PodcastSearchResults(
              controller: ctrl,
              query: trimmed,
              onOpenPodcastShow: widget.onOpenPodcastShow,
            ),
          if (_filter != SearchFilter.podcasts &&
              (_searchingOnline ||
                  _onlineError != null ||
                  _onlineQuery.isNotEmpty)) ...[
            const SizedBox(height: 28),
            _buildOnlineSection(ctrl),
          ],
        ],
      ),
    );
  }

  Widget _buildOnlineSection(PlayerController ctrl) {
    final onlineAlbumsOnly =
        _onlineAlbums.where((a) => !isOnlinePlaylist(a)).toList();
    final onlinePlaylistsOnly = _onlineAlbums.where(isOnlinePlaylist).toList();
    final showArtists =
        _filter == SearchFilter.all || _filter == SearchFilter.artists;
    final showAlbums =
        _filter == SearchFilter.all || _filter == SearchFilter.albums;
    final showPlaylists =
        _filter == SearchFilter.all || _filter == SearchFilter.playlists;
    final showSongs =
        _filter == SearchFilter.all || _filter == SearchFilter.songs;
    final hasAnyVisibleOnline = (showArtists && _onlineArtists.isNotEmpty) ||
        (showAlbums && onlineAlbumsOnly.isNotEmpty) ||
        (showPlaylists && onlinePlaylistsOnly.isNotEmpty) ||
        (showSongs && _onlineTracks.isNotEmpty);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t('Online').toUpperCase(),
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.9,
            color: AppTheme.zinc400,
          ),
        ),
        const SizedBox(height: 12),
        if (_searchingOnline)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Text(
                  t('Searching...'),
                  style: const TextStyle(
                    fontSize: 13.5,
                    color: AppTheme.zinc400,
                  ),
                ),
              ],
            ),
          )
        else if (_onlineError != null)
          if (!Platform.isAndroid &&
              _onlineError!.toLowerCase().contains('yt-dlp'))
            _YtDlpSetupCard(
              errorText: _onlineError!,
              onOpenSettings: widget.onOpenOnlineSettings,
              onRetry: _onlineQuery.isNotEmpty
                  ? () => unawaited(_runOnlineSearch(_onlineQuery))
                  : null,
            )
          else
            OnlineErrorBanner(
              message: _onlineError!,
              onRetry: _onlineQuery.isNotEmpty
                  ? () => unawaited(_runOnlineSearch(_onlineQuery))
                  : null,
            )
        else if (!hasAnyVisibleOnline)
          Text(
            t('No matching tracks found.'),
            style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc400),
          )
        else ...[
          if (showArtists && _onlineArtists.isNotEmpty)
            OnlineArtistsShelf(
              artists: _onlineArtists,
              horizontalPadding: 0,
              onOpenArtist: widget.onOpenArtist,
            ),
          if (showAlbums && onlineAlbumsOnly.isNotEmpty) ...[
            Text(
              t('Online Albums'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 212,
              child: DesktopHorizontalScroll(
                builder: (context, shelfCtrl) => ListView.separated(
                  controller: shelfCtrl,
                  scrollDirection: Axis.horizontal,
                  itemCount: onlineAlbumsOnly.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final album = onlineAlbumsOnly[index];
                    return _OnlineAlbumCard(
                      album: album,
                      onTap: () => unawaited(
                        showOnlineAlbumModal(
                          context,
                          controller: ctrl,
                          album: album,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 22),
          ],
          if (showPlaylists && onlinePlaylistsOnly.isNotEmpty) ...[
            Text(
              t('Online Playlists'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 212,
              child: DesktopHorizontalScroll(
                builder: (context, shelfCtrl) => ListView.separated(
                  controller: shelfCtrl,
                  scrollDirection: Axis.horizontal,
                  itemCount: onlinePlaylistsOnly.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (context, index) {
                    final pl = onlinePlaylistsOnly[index];
                    return _OnlineAlbumCard(
                      album: pl,
                      onTap: () => unawaited(
                        showOnlineAlbumModal(
                          context,
                          controller: ctrl,
                          album: pl,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 22),
          ],
          if (showSongs && _onlineTracks.isNotEmpty) ...[
            Text(
              t('Online Songs'),
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc300,
              ),
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < _onlineTracks.length; i++)
              _OnlineTrackRow(
                controller: ctrl,
                track: _onlineTracks[i],
                downloading:
                    _downloadingTrackIds.contains(_onlineTracks[i].id),
                onPlay: () => unawaited(
                  ctrl.playOnlineTracks(_onlineTracks, startIndex: i),
                ),
                onDownload: () =>
                    unawaited(_downloadOnlineTrack(_onlineTracks[i])),
              ),
          ],
        ],
      ],
    );
  }
}

class _SearchPlaylistCard extends StatefulWidget {
  const _SearchPlaylistCard({
    required this.playlist,
    required this.onTap,
    required this.onPlay,
  });

  final UiPlaylistInfo playlist;
  final VoidCallback onTap;
  final VoidCallback onPlay;

  @override
  State<_SearchPlaylistCard> createState() => _SearchPlaylistCardState();
}

class _SearchPlaylistCardState extends State<_SearchPlaylistCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final pl = widget.playlist;
    final subtitle = pl.trackCount == 1
        ? t('{n} track', {'n': pl.trackCount})
        : t('{n} tracks', {'n': pl.trackCount});
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? AppTheme.zinc800.withValues(alpha: 0.70)
            : AppTheme.zinc900.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          child: Container(
            width: 152,
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: CoverArt(
                          path: pl.cover,
                          borderRadius: AppTheme.radiusXs,
                          iconSize: 32,
                          fallbackIcon: AppIcons.queue,
                        ),
                      ),
                      if (_hovered)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: Material(
                            color: AppTheme.accent500,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusXs)),
                            elevation: 3,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                              onTap: widget.onPlay,
                              child: const Padding(
                                padding: EdgeInsets.all(8),
                                child: Icon(
                                  AppIcons.play,
                                  size: 16,
                                  color: AppTheme.zinc950,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  pl.name,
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
                  subtitle,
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
        ),
      ),
    );
  }
}

class _SearchArtistCard extends StatefulWidget {
  const _SearchArtistCard({
    required this.artist,
    required this.onTap,
    required this.onPlay,
  });

  final UiArtistRow artist;
  final VoidCallback onTap;
  final VoidCallback onPlay;

  @override
  State<_SearchArtistCard> createState() => _SearchArtistCardState();
}

class _SearchArtistCardState extends State<_SearchArtistCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final artist = widget.artist;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? AppTheme.zinc800.withValues(alpha: 0.70)
            : AppTheme.zinc900.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          child: Container(
            width: 148,
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      Center(
                        child: AspectRatio(
                          aspectRatio: 1,
                          child: CoverArt(
                            path: artist.cover,
                            borderRadius: 999,
                            iconSize: 34,
                            fallbackIcon: AppIcons.person,
                          ),
                        ),
                      ),
                      Positioned(
                        right: 2,
                        bottom: 2,
                        child: HoverPlayButton(
                          size: 34,
                          reveal: true,
                          isParentHovered: _hovered,
                          onPressed: widget.onPlay,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  artist.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc100,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchAlbumCard extends StatefulWidget {
  const _SearchAlbumCard({
    required this.album,
    required this.onTap,
    required this.onPlay,
  });

  final UiAlbumRow album;
  final VoidCallback onTap;
  final VoidCallback onPlay;

  @override
  State<_SearchAlbumCard> createState() => _SearchAlbumCardState();
}

class _SearchAlbumCardState extends State<_SearchAlbumCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final subtitle = album.year != null
        ? '${album.albumArtist} · ${album.year}'
        : album.albumArtist;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? AppTheme.zinc800.withValues(alpha: 0.70)
            : AppTheme.zinc900.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      CoverArt(
                        path: album.cover,
                        borderRadius: AppTheme.radiusXs,
                        iconSize: 36,
                      ),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: HoverPlayButton(
                          size: 36,
                          reveal: true,
                          isParentHovered: _hovered,
                          onPressed: widget.onPlay,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  album.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc100,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle.isNotEmpty ? subtitle : t('Unknown Artist'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.zinc400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OnlineAlbumCard extends StatefulWidget {
  const _OnlineAlbumCard({
    required this.album,
    required this.onTap,
  });

  final UiOnlineAlbum album;
  final VoidCallback onTap;

  @override
  State<_OnlineAlbumCard> createState() => _OnlineAlbumCardState();
}

class _OnlineAlbumCardState extends State<_OnlineAlbumCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final artist =
        album.artist.isNotEmpty ? album.artist : t('Unknown Artist');
    final subtitle = album.year != null ? '$artist · ${album.year}' : artist;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? AppTheme.zinc800.withValues(alpha: 0.70)
            : AppTheme.zinc900.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        child: InkWell(
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          child: Container(
            width: 156,
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: OnlineCoverArt(
                    coverUrl: album.coverUrl,
                    coverPath: album.cover,
                    borderRadius: AppTheme.radiusXs,
                    iconSize: 36,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  album.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc100,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.zinc400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OnlineTrackRow extends StatefulWidget {
  const _OnlineTrackRow({
    required this.controller,
    required this.track,
    required this.downloading,
    required this.onPlay,
    required this.onDownload,
  });

  final PlayerController controller;
  final UiOnlineTrack track;
  final bool downloading;
  final VoidCallback onPlay;
  final VoidCallback onDownload;

  @override
  State<_OnlineTrackRow> createState() => _OnlineTrackRowState();
}

class _OnlineTrackRowState extends State<_OnlineTrackRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tr = widget.track;
    final artist = tr.artist.isNotEmpty ? tr.artist : t('Unknown Artist');
    final subtitle = tr.album.isNotEmpty ? '$artist · ${tr.album}' : artist;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: _hovered
            ? AppTheme.zinc800.withValues(alpha: 0.45)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        child: InkWell(
          onTap: widget.onPlay,
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              children: [
                OnlineCoverArt(
                  coverUrl: tr.coverUrl,
                  coverPath: tr.cover,
                  size: 42,
                  borderRadius: AppTheme.radiusXs,
                  iconSize: 20,
                  fallbackIcon: AppIcons.songs,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              tr.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: AppTheme.zinc100,
                              ),
                            ),
                          ),
                          if (tr.inLibrary) ...[
                            const SizedBox(width: 8),
                            const InLibraryBadge(),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  formatDuration(tr.durationSeconds),
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.zinc400,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: t('Play'),
                  icon: const Icon(
                    AppIcons.play,
                    color: AppTheme.accent400,
                  ),
                  onPressed: widget.onPlay,
                ),
                IconButton(
                  tooltip: t('Download Track'),
                  icon: widget.downloading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(
                          AppIcons.download,
                          size: 19,
                          color: AppTheme.zinc300,
                        ),
                  onPressed: widget.downloading ? null : widget.onDownload,
                ),
                OnlineTrackQueueMenu.online(
                  controller: widget.controller,
                  track: tr,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _YtDlpSetupCard extends StatelessWidget {
  const _YtDlpSetupCard({
    required this.errorText,
    this.onOpenSettings,
    this.onRetry,
  });

  final String errorText;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final installCmd = Platform.isWindows
        ? 'winget install yt-dlp.yt-dlp'
        : 'sudo apt install yt-dlp';

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(color: AppTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                AppIcons.terminal,
                size: 18,
                color: AppTheme.accent400,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  t('Online search on desktop needs yt-dlp'),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.editorialPaper,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            t(
              'Install yt-dlp once using the command below, then attach it in Settings → Modules.',
            ),
            style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: AppTheme.zinc950,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              border: Border.all(color: AppTheme.hairline),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SelectableText(
                    installCmd,
                    style: AppTheme.monoStyle(
                      fontSize: 12,
                      color: AppTheme.zinc200,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: t('Copy'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    unawaited(Clipboard.setData(ClipboardData(text: installCmd)));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(t('Command copied')),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  icon: const Icon(
                    AppIcons.copy,
                    size: 15,
                    color: AppTheme.zinc400,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (onOpenSettings != null)
                FilledButton.icon(
                  onPressed: onOpenSettings,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent500,
                    foregroundColor: AppTheme.zinc950,
                  ),
                  icon: const Icon(AppIcons.settings, size: 15),
                  label: Text(
                    t('Open Settings'),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              if (onRetry != null)
                OutlinedButton(
                  onPressed: onRetry,
                  child: Text(t('Retry')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
