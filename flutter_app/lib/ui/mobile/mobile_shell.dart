import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/state/search_history_store.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/mobile/mini_player.dart';
import 'package:neomodern/ui/mobile/mobile_detail_pages.dart';
import 'package:neomodern/ui/mobile/mobile_sheet.dart';
import 'package:neomodern/ui/mobile/now_playing_sheet.dart';
import 'package:neomodern/ui/online_album_dialog.dart';
import 'package:neomodern/ui/playlist_import_dialog.dart';
import 'package:neomodern/ui/podcasts_view.dart';
import 'package:neomodern/ui/profiles_dialog.dart';
import 'package:neomodern/ui/settings_view.dart';
import 'package:neomodern/ui/track_menu.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';
import 'package:neomodern/ui/widgets/genre_cover_art.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';
import 'package:neomodern/ui/widgets/neomodern_logo.dart';
import 'package:neomodern/ui/widgets/online_queue_menu.dart';
import 'package:neomodern/ui/widgets/online_search_helpers.dart';
import 'package:neomodern/ui/widgets/podcast_home_section.dart';
import 'package:neomodern/ui/widgets/profile_avatar.dart';
import 'package:neomodern/ui/widgets/swipe_track_action.dart';
import 'package:neomodern/ui/widgets/update_banner.dart';

enum MobileNavTab {
  home,
  search,
  library,
}

enum _HomeFilter { all, mixes, albums }

enum _LibraryFilter {
  all,
  playlists,
  albums,
  artists,
  songs,
  podcasts,
}

enum _LibrarySort { recents, alpha }

class MobileShell extends StatefulWidget {
  const MobileShell({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<MobileShell> createState() => _MobileShellState();
}

class _MobileShellState extends State<MobileShell> {
  final GlobalKey<NavigatorState> _contentNavKey = GlobalKey<NavigatorState>();
  final GlobalKey<_LibraryTabState> _libraryTabKey = GlobalKey<_LibraryTabState>();
  final ValueNotifier<int> _rootRev = ValueNotifier<int>(0);

  MobileNavTab _tab = MobileNavTab.home;
  final Set<MobileNavTab> _visitedTabs = {MobileNavTab.home};
  String _searchInitialQuery = '';
  bool _searchInitialPodcastFilter = false;
  int _searchTabNonce = 0;

  bool _hasAudioPermission = true;
  bool _requestingPermission = false;
  StreamSubscription<void>? _openNowPlayingSub;

  @override
  void initState() {
    super.initState();
    if (AndroidPlatformBridge.isAndroid) {
      unawaited(_checkAudioPermission());
      _openNowPlayingSub = AndroidPlatformBridge.onOpenNowPlaying.listen((_) {
        _openNowPlayingFromNotification();
      });
      unawaited(_consumePendingOpenNowPlaying());
    }
  }

  @override
  void dispose() {
    unawaited(_openNowPlayingSub?.cancel());
    _openNowPlayingSub = null;
    _rootRev.dispose();
    super.dispose();
  }

  Future<void> _consumePendingOpenNowPlaying() async {
    final pending = await AndroidPlatformBridge.consumePendingOpenNowPlaying();
    if (pending && mounted) {
      _openNowPlayingFromNotification();
    }
  }

  void _openNowPlayingFromNotification() {
    if (!mounted) return;
    final ctrl = widget.controller;
    if (ctrl.snapshot.current == null) return;
    unawaited(
      showNowPlayingSheet(
        context,
        controller: ctrl,
        onOpenArtist: _openArtist,
        onOpenAlbum: (id) => _openAlbum(PlatformInt64Util.from(id)),
      ),
    );
  }

  Future<void> _checkAudioPermission() async {
    try {
      final granted = await AndroidPlatformBridge.checkAudioPermission();
      if (mounted && granted != _hasAudioPermission) {
        setState(() => _hasAudioPermission = granted);
        _rootRev.value++;
      }
    } catch (_) {}
  }

  Future<void> _requestAudioPermissionAndScan() async {
    if (_requestingPermission) return;
    setState(() => _requestingPermission = true);
    try {
      final granted = await AndroidPlatformBridge.requestAudioPermission();
      if (!mounted) return;
      setState(() {
        _hasAudioPermission = granted;
        _requestingPermission = false;
      });
      _rootRev.value++;
      if (!granted) return;

      String? musicDir;
      try {
        musicDir = await defaultMusicDir();
      } catch (_) {}

      final ctrl = widget.controller;
      if (musicDir != null &&
          musicDir.isNotEmpty &&
          !ctrl.folders.any((f) => f.path == musicDir)) {
        await ctrl.addFolder(musicDir);
      }
      await ctrl.rescanLibrary();
    } catch (_) {
      if (mounted) {
        setState(() => _requestingPermission = false);
      }
    }
  }

  Future<void> _scanQrCode() async {
    String? scanned;
    try {
      scanned = await AndroidPlatformBridge.scanQrCode();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t('QR scan failed: {error}', {'error': '$e'})),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final code = scanned?.trim();
    if (code == null || code.isEmpty || !mounted) return;

    final lower = code.toLowerCase();
    if (lower.startsWith('foomodern://') || lower.startsWith('neomodern://')) {
      final err = await widget.controller.connectPairLink(code);
      if (!mounted) return;
      if (err == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(t('Paired successfully!')),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Row(
          children: [
            const Icon(
              AppIcons.qrScan,
              size: 20,
              color: AppTheme.accent500,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                t('Scanned QR Code'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Pairing / party code detected:'),
              style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.zinc950,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: AppTheme.zinc800),
              ),
              child: SelectableText(
                code,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.zinc100,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: code)));
              Navigator.of(dialogCtx).pop();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(t('Copied QR code to clipboard.')),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            },
            icon: const Icon(AppIcons.copy, size: 16),
            label: Text(t('Copy')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.accent500,
              foregroundColor: AppTheme.zinc950,
            ),
            child: Text(t('Done')),
          ),
        ],
      ),
    );
  }

  void _pushDetail(WidgetBuilder builder) {
    final nav = _contentNavKey.currentState;
    if (nav != null) {
      unawaited(nav.push<void>(MobileSheetRoute<void>(builder: builder)));
    } else {
      unawaited(pushMobileSheet<void>(context, builder: builder));
    }
  }

  void _openAlbum(PlatformInt64 albumId) {
    _pushDetail(
      (_) => MobileAlbumPage(
        controller: widget.controller,
        albumId: albumId,
        onOpenArtist: _openArtist,
      ),
    );
  }

  void _openArtist(String name) {
    _pushDetail(
      (_) => MobileArtistPage(
        controller: widget.controller,
        artistName: name,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openPlaylist(PlatformInt64 id) {
    _pushDetail(
      (_) => MobilePlaylistPage(
        controller: widget.controller,
        playlistId: id,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openMix(String mixId) {
    _pushDetail(
      (_) => MobileMixPage(
        controller: widget.controller,
        mixId: mixId,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openFavorites() {
    _pushDetail(
      (_) => MobileFavoritesPage(
        controller: widget.controller,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openSongs() {
    _pushDetail(
      (_) => MobileSongsPage(
        controller: widget.controller,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openRecap() {
    _pushDetail(
      (_) => MobileRecapPage(
        controller: widget.controller,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openSettings() {
    _pushDetail(
      (_) => MobileSettingsPage(controller: widget.controller),
    );
  }

  void _openFolderSettings() {
    _pushDetail(
      (_) => MobileSettingsPage(
        controller: widget.controller,
        initialCategory: SettingsCategory.library,
      ),
    );
  }

  void _openFolders() {
    _pushDetail(
      (_) => MobileFoldersPage(
        controller: widget.controller,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _openOffline() {
    _pushDetail(
      (_) => MobileOfflinePage(controller: widget.controller),
    );
  }

  void _openDownloads() {
    _pushDetail(
      (_) => MobileDownloadsPage(controller: widget.controller),
    );
  }

  void _openSources() {
    _pushDetail(
      (_) => MobileSourcesPage(controller: widget.controller),
    );
  }

  void _openPodcasts() {
    _contentNavKey.currentState?.popUntil((r) => r.isFirst);
    setState(() {
      if (_tab != MobileNavTab.search) {
        _searchInitialQuery = '';
      }
      _visitedTabs.add(MobileNavTab.library);
      _tab = MobileNavTab.library;
    });
    _rootRev.value++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _libraryTabKey.currentState?.showPodcasts();
    });
  }

  void _openPodcastSearch(String query) {
    _contentNavKey.currentState?.popUntil((r) => r.isFirst);
    setState(() {
      _searchInitialQuery = query;
      _searchInitialPodcastFilter = true;
      _searchTabNonce++;
      _visitedTabs.add(MobileNavTab.search);
      _tab = MobileNavTab.search;
    });
    _rootRev.value++;
  }

  void _openPodcastShow(PlatformInt64 feedId) {
    _pushDetail(
      (_) => Scaffold(
        backgroundColor: AppTheme.zinc950,
        body: SafeArea(
          bottom: false,
          child: PodcastsView(
            controller: widget.controller,
            embeddedMobile: true,
            initialFeedId: feedId,
          ),
        ),
      ),
    );
  }

  void _openGenre(String genre) {
    _pushDetail(
      (_) => MobileGenrePage(
        name: genre,
        controller: widget.controller,
        onOpenArtist: _openArtist,
        onOpenAlbum: _openAlbum,
      ),
    );
  }

  void _selectTab(MobileNavTab next) {
    _contentNavKey.currentState?.popUntil((r) => r.isFirst);
    if (_tab == next) return;
    setState(() {
      if (next != MobileNavTab.search) {
        _searchInitialQuery = '';
        _searchInitialPodcastFilter = false;
      } else if (_tab != MobileNavTab.search) {
        _searchInitialPodcastFilter = false;
        _searchTabNonce++;
      }
      _visitedTabs.add(next);
      _tab = next;
    });
    _rootRev.value++;
  }

  Widget _buildTabStack(PlayerController ctrl) {
    return DirectionalIndexedStack(
      index: _tab.index,
      children: [
        _visitedTabs.contains(MobileNavTab.home)
            ? _HomeTab(
                controller: ctrl,
                hasPermissionBanner: !_hasAudioPermission,
                onOpenAlbum: _openAlbum,
                onOpenArtist: _openArtist,
                onOpenPlaylist: _openPlaylist,
                onOpenMix: _openMix,
                onOpenFavorites: _openFavorites,
                onOpenSongs: _openSongs,
                onOpenSettings: _openSettings,
                onOpenFolderSettings: _openFolderSettings,
                onOpenSearch: () => _selectTab(MobileNavTab.search),
                onOpenPodcasts: _openPodcasts,
                onOpenPodcastShow: _openPodcastShow,
                onScanQr: AndroidPlatformBridge.isAndroid ? _scanQrCode : null,
              )
            : const SizedBox.shrink(),
        _visitedTabs.contains(MobileNavTab.search)
            ? _SearchTab(
                controller: ctrl,
                initialQuery: _searchInitialQuery,
                queryNonce: _searchTabNonce,
                podcastFilter: _searchInitialPodcastFilter,
                onOpenAlbum: _openAlbum,
                onOpenArtist: _openArtist,
                onOpenPlaylist: _openPlaylist,
                onOpenPodcastShow: _openPodcastShow,
                onOpenGenre: _openGenre,
                onOpenRecap: _openRecap,
              )
            : const SizedBox.shrink(),
        _visitedTabs.contains(MobileNavTab.library)
            ? _LibraryTab(
                key: _libraryTabKey,
                controller: ctrl,
                onOpenPlaylist: _openPlaylist,
                onOpenAlbum: _openAlbum,
                onOpenArtist: _openArtist,
                onOpenFavorites: _openFavorites,
                onOpenSongs: _openSongs,
                onOpenSettings: _openSettings,
                onOpenFolders: _openFolders,
                onOpenOffline: _openOffline,
                onOpenDownloads: _openDownloads,
                onOpenSources: _openSources,
                onSearchPodcasts: _openPodcastSearch,
              )
            : const SizedBox.shrink(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final baseTheme = Theme.of(context);
    final snackBottomInset = mobileBottomClearance(context, ctrl) + 8;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final nav = _contentNavKey.currentState;
        if (nav != null && nav.canPop()) {
          nav.pop();
        } else if (_tab != MobileNavTab.home) {
          _selectTab(MobileNavTab.home);
        } else {
          unawaited(SystemNavigator.pop());
        }
      },
      child: Theme(
        data: baseTheme.copyWith(
          snackBarTheme: baseTheme.snackBarTheme.copyWith(
            behavior: SnackBarBehavior.floating,
            insetPadding: EdgeInsets.fromLTRB(16, 0, 16, snackBottomInset),
          ),
        ),
        child: Scaffold(
          backgroundColor: AppTheme.zinc950,
          body: Stack(
            fit: StackFit.expand,
            children: [
            Column(
              children: [
                if (!_hasAudioPermission)
                  SafeArea(
                    bottom: false,
                    child: Container(
                      width: double.infinity,
                      margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppTheme.zinc900,
                        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                        border: Border.all(
                          color: AppTheme.accent500.withAlpha(110),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            AppIcons.library,
                            size: 20,
                            color: AppTheme.accent500,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t('Allow access to your music files'),
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: AppTheme.zinc100,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  t(
                                    'Grant audio permission to scan and play songs on your device.',
                                  ),
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton(
                            onPressed: _requestingPermission
                                ? null
                                : _requestAudioPermissionAndScan,
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTheme.accent500,
                              foregroundColor: AppTheme.zinc950,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              minimumSize: const Size(0, 34),
                            ),
                            child: Text(
                              _requestingPermission
                                  ? t('Waiting...')
                                  : t('Allow'),
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (ctrl.showUpdateBanner)
                  SafeArea(
                    bottom: false,
                    top: _hasAudioPermission,
                    child: UpdateBanner(controller: ctrl, compact: true),
                  ),

                // Nested navigator keeps MiniPlayer + bottom nav persistent
                // across Album, Artist, Playlist, Mix, Genre, and Settings.
                Expanded(
                  child: Navigator(
                    key: _contentNavKey,
                    onGenerateRoute: (_) => PageRouteBuilder<void>(
                      transitionDuration: Duration.zero,
                      reverseTransitionDuration: Duration.zero,
                      pageBuilder: (context, _, _) => ValueListenableBuilder<int>(
                        valueListenable: _rootRev,
                        builder: (context, _, _) => ListenableBuilder(
                          listenable: ctrl,
                          builder: (context, _) => _buildTabStack(ctrl),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),

            // Floating bottom gradient scrim + MiniPlayer + 3-tab bottom bar
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0.0, 0.45, 1.0],
                    colors: [
                      Colors.transparent,
                      AppTheme.zinc950.withValues(alpha: 0.80),
                      AppTheme.zinc950.withValues(alpha: 0.96),
                    ],
                  ),
                ),
                child: Padding(
                  padding: EdgeInsets.only(top: 32, bottom: bottomInset),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListenableBuilder(
                        listenable: ctrl,
                        builder: (context, _) => MiniPlayer(
                          controller: ctrl,
                          onOpenArtist: _openArtist,
                          onOpenAlbum: (id) =>
                              _openAlbum(PlatformInt64Util.from(id)),
                        ),
                      ),
                      _MobileBottomTabBar(
                        key: const ValueKey('mobile_bottom_nav'),
                        current: _tab,
                        onSelect: _selectTab,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            ErrorToastOverlay(
              message: ctrl.lastError,
              onDismiss: ctrl.clearError,
              bottomOffset: bottomInset + 136,
            ),

            if (ctrl.isProfileLocked) ProfileLockOverlay(controller: ctrl),
          ],
        ),
        ),
      ),
    );
  }
}

class _MobileBottomTabBar extends StatelessWidget {
  const _MobileBottomTabBar({
    super.key,
    required this.current,
    required this.onSelect,
  });

  final MobileNavTab current;
  final ValueChanged<MobileNavTab> onSelect;

  @override
  Widget build(BuildContext context) {
    const items = [
      (MobileNavTab.home, AppIcons.home, AppIcons.home, 'Home'),
      (
        MobileNavTab.search,
        AppIcons.search,
        AppIcons.search,
        'Search',
      ),
      (
        MobileNavTab.library,
        AppIcons.library,
        AppIcons.library,
        'Library',
      ),
    ];

    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          for (final entry in items)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onSelect(entry.$1),
                child: Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        current == entry.$1 ? entry.$2 : entry.$3,
                        size: 24,
                        color: current == entry.$1
                            ? Colors.white
                            : AppTheme.zinc400,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        t(entry.$4),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: current == entry.$1
                              ? FontWeight.w500
                              : FontWeight.w400,
                          color: current == entry.$1
                              ? Colors.white
                              : AppTheme.zinc400,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tab 1: Home (HomeTab.svelte parity)
// ---------------------------------------------------------------------------

class _HomeQuickTile {
  const _HomeQuickTile({
    required this.key,
    required this.isAlbum,
    required this.id,
    required this.title,
    this.cover,
    this.playlist,
  });

  final String key;
  final bool isAlbum;
  final PlatformInt64 id;
  final String title;
  final String? cover;
  final UiPlaylistInfo? playlist;
}

class _HomeTab extends StatefulWidget {
  const _HomeTab({
    required this.controller,
    required this.hasPermissionBanner,
    required this.onOpenAlbum,
    required this.onOpenArtist,
    required this.onOpenPlaylist,
    required this.onOpenMix,
    required this.onOpenFavorites,
    required this.onOpenSongs,
    required this.onOpenSettings,
    required this.onOpenFolderSettings,
    required this.onOpenSearch,
    this.onOpenPodcasts,
    this.onOpenPodcastShow,
    this.onScanQr,
  });

  final PlayerController controller;
  final bool hasPermissionBanner;
  final ValueChanged<PlatformInt64> onOpenAlbum;
  final ValueChanged<String> onOpenArtist;
  final ValueChanged<PlatformInt64> onOpenPlaylist;
  final ValueChanged<String> onOpenMix;
  final VoidCallback onOpenFavorites;
  final VoidCallback onOpenSongs;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenFolderSettings;
  final VoidCallback onOpenSearch;
  final VoidCallback? onOpenPodcasts;
  final ValueChanged<PlatformInt64>? onOpenPodcastShow;
  final VoidCallback? onScanQr;

  @override
  State<_HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<_HomeTab> {
  _HomeFilter _filter = _HomeFilter.all;

  List<_HomeQuickTile> _buildQuickTiles(
    PlayerController ctrl,
    UiHomeFeed? feed,
  ) {
    final tiles = <_HomeQuickTile>[];
    final seen = <String>{};

    for (final p in ctrl.pinnedItems) {
      final key = '${p.kind}:${p.targetId}';
      if (seen.contains(key)) continue;
      seen.add(key);
      UiPlaylistInfo? matchedPl;
      if (p.kind == 'playlist') {
        for (final pl in ctrl.playlists) {
          if (pl.id == p.targetId) {
            matchedPl = pl;
            break;
          }
        }
      }
      tiles.add(
        _HomeQuickTile(
          key: key,
          isAlbum: p.kind == 'album',
          id: p.targetId,
          title: p.title,
          cover: p.coverPath,
          playlist: matchedPl,
        ),
      );
      if (tiles.length >= 7) return tiles;
    }

    for (final pl in ctrl.playlists) {
      final key = 'playlist:${pl.id}';
      if (seen.contains(key)) continue;
      seen.add(key);
      tiles.add(
        _HomeQuickTile(
          key: key,
          isAlbum: false,
          id: pl.id,
          title: pl.name,
          cover: pl.cover,
          playlist: pl,
        ),
      );
      if (tiles.length >= 7) return tiles;
    }

    final albumSource = (feed != null && feed.recentlyPlayedAlbums.isNotEmpty)
        ? feed.recentlyPlayedAlbums
        : (feed?.recentlyAddedAlbums ?? const <UiAlbumRow>[]);
    for (final a in albumSource) {
      final key = 'album:${a.id}';
      if (seen.contains(key)) continue;
      seen.add(key);
      tiles.add(
        _HomeQuickTile(
          key: key,
          isAlbum: true,
          id: a.id,
          title: a.title,
          cover: a.cover,
        ),
      );
      if (tiles.length >= 7) break;
    }
    return tiles;
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final feed = ctrl.homeFeed;
    final topInset =
        widget.hasPermissionBanner ? 0.0 : MediaQuery.paddingOf(context).top;
    final screenW = MediaQuery.sizeOf(context).width;
    final cardWidth = (screenW * 0.42).clamp(132.0, 176.0);
    final hasPodcasts = ctrl.podcastShows.isNotEmpty ||
        ctrl.podcastContinue.isNotEmpty ||
        ctrl.podcastLatest.isNotEmpty;
    final hasAnyContent = ctrl.trackCount > 0 ||
        (feed?.hasHistory ?? false) ||
        ctrl.favoriteCount > 0 ||
        (feed?.mixes.isNotEmpty ?? false) ||
        hasPodcasts;

    return CustomScrollView(
      slivers: [
        // Sticky #111318 top bar with ProfileBadgeButton + scrollable chips
        SliverPersistentHeader(
          pinned: true,
          delegate: _StickyHomeBarDelegate(
            height: topInset + 64,
            topInset: topInset,
            child: Container(
              color: AppTheme.zinc950,
              padding: EdgeInsets.fromLTRB(12, topInset + 10, 8, 8),
              child: Row(
                children: [
                  _CircularProfileButton(
                    controller: ctrl,
                    onTap: () => showProfilesDialog(context, ctrl),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ShaderMask(
                      shaderCallback: (rect) => const LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        stops: [0.0, 0.88, 1.0],
                        colors: [
                          Colors.black,
                          Colors.black,
                          Colors.transparent,
                        ],
                      ).createShader(rect),
                      blendMode: BlendMode.dstIn,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.only(right: 20),
                        child: Row(
                          children: [
                            _HomeChip(
                              label: 'All',
                              active: _filter == _HomeFilter.all,
                              onTap: () =>
                                  setState(() => _filter = _HomeFilter.all),
                            ),
                            const SizedBox(width: 8),
                            _HomeChip(
                              label: 'Mixes',
                              active: _filter == _HomeFilter.mixes,
                              onTap: () =>
                                  setState(() => _filter = _HomeFilter.mixes),
                            ),
                            const SizedBox(width: 8),
                            _HomeChip(
                              label: t('Albums'),
                              active: _filter == _HomeFilter.albums,
                              onTap: () =>
                                  setState(() => _filter = _HomeFilter.albums),
                            ),
                            const SizedBox(width: 8),
                            _HomeChip(
                              label: t('Songs'),
                              onTap: widget.onOpenSongs,
                            ),
                            const SizedBox(width: 8),
                            _HomeChip(
                              label: t('Podcasts'),
                              onTap: widget.onOpenPodcasts ?? () {},
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.onScanQr != null)
                    IconButton(
                      tooltip: t('Scan QR'),
                      padding: const EdgeInsets.all(6),
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      icon: const Icon(
                        AppIcons.qrScan,
                        size: 20,
                        color: AppTheme.zinc100,
                      ),
                      onPressed: widget.onScanQr,
                    ),
                ],
              ),
            ),
          ),
        ),

        if (!hasAnyContent)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                28,
                24,
                28,
                mobileBottomClearance(context, ctrl),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: AppTheme.accent500.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                    ),
                    alignment: Alignment.center,
                    child: const NeoModernLogo(
                      size: 32,
                      color: AppTheme.accent500,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    t('Welcome to NeoModern'),
                    textAlign: TextAlign.center,
                    style: AppTheme.displayStyle(
                      fontSize: 24,
                      color: AppTheme.editorialPaper,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    t(
                      'Add a music folder or search online to start listening right away.',
                    ),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: AppTheme.zinc400,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: widget.onOpenFolderSettings,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.accent500,
                          foregroundColor: AppTheme.zinc950,
                        ),
                        icon: const Icon(AppIcons.folderOpen, size: 18),
                        label: Text(
                          t('Open Folder Settings'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: widget.onOpenSearch,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppTheme.zinc100,
                          side: const BorderSide(color: AppTheme.zinc700),
                        ),
                        icon: const Icon(AppIcons.search, size: 17),
                        label: Text(t('Search online')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: mobileBottomClearance(context, ctrl),
            ),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // 2-column 56px quick access grid
                if (ctrl.trackCount > 0 ||
                    ctrl.favoriteCount > 0 ||
                    (feed?.mixes.isNotEmpty ?? false) ||
                    (feed?.recentlyPlayedAlbums.isNotEmpty ?? false) ||
                    (feed?.recentlyAddedAlbums.isNotEmpty ?? false) ||
                    ctrl.playlists.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 22),
                    child: _buildQuickGrid(ctrl, feed),
                  ),

                // Podcasts shelves
                if (_filter == _HomeFilter.all && hasPodcasts) ...[
                  PodcastHomeSection(
                    controller: ctrl,
                    onOpenPodcasts: widget.onOpenPodcasts,
                    onOpenPodcastShow: widget.onOpenPodcastShow,
                    mobile: true,
                  ),
                  const SizedBox(height: 22),
                ],

                // Daily Mixes carousel
                if (_filter == _HomeFilter.all || _filter == _HomeFilter.mixes)
                  if (feed != null && feed.mixes.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Container(
                        padding: const EdgeInsets.only(bottom: 6),
                        decoration: const BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: AppTheme.hairline),
                          ),
                        ),
                        child: Text(
                          t('Daily Mixes'),
                          style: AppTheme.displayStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w400,
                            color: AppTheme.editorialPaper,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: cardWidth + 62,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: feed.mixes.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 14),
                        itemBuilder: (context, i) {
                          final mix = feed.mixes[i];
                          return GestureDetector(
                            onTap: () => widget.onOpenMix(mix.id),
                            child: SizedBox(
                              width: cardWidth,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  MixCoverArt(
                                    mix: mix,
                                    size: cardWidth,
                                    borderRadius: 3,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    mix.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: AppTheme.zinc50,
                                    ),
                                  ),
                                  if (mix.subtitle.isNotEmpty)
                                    Text(
                                      mix.subtitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: AppTheme.zinc400,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],

                // Recently Played albums shelf
                if ((_filter == _HomeFilter.all ||
                        _filter == _HomeFilter.albums) &&
                    feed != null &&
                    feed.recentlyPlayedAlbums.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Container(
                      padding: const EdgeInsets.only(bottom: 6),
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: AppTheme.hairline),
                        ),
                      ),
                      child: Text(
                        t('Recently Played'),
                        style: AppTheme.displayStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w400,
                          color: AppTheme.editorialPaper,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                  ),
                  _AlbumShelf(
                    albums: feed.recentlyPlayedAlbums,
                    cardWidth: cardWidth,
                    onTap: widget.onOpenAlbum,
                  ),
                  const SizedBox(height: 22),
                ],

                // Favorites preview
                if ((_filter == _HomeFilter.all ||
                        _filter == _HomeFilter.mixes) &&
                    ctrl.favoriteTracks.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Container(
                      padding: const EdgeInsets.only(bottom: 4),
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: AppTheme.hairline),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              t('Favorites'),
                              style: AppTheme.displayStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w400,
                                color: AppTheme.editorialPaper,
                                letterSpacing: -0.2,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: widget.onOpenFavorites,
                            style: TextButton.styleFrom(
                              foregroundColor: AppTheme.accent400,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: Text(t('See all')),
                          ),
                        ],
                      ),
                    ),
                  ),
                  for (var i = 0;
                      i < math.min(4, ctrl.favoriteTracks.length);
                      i++)
                    MobileTrackTile(
                      controller: ctrl,
                      track: ctrl.favoriteTracks[i],
                      showAlbumInSubtitle: false,
                      onTap: () => ctrl.playFavorites(i),
                      onOpenArtist: widget.onOpenArtist,
                      onOpenAlbum: widget.onOpenAlbum,
                    ),
                  const SizedBox(height: 16),
                ],

                // Recently Added albums shelf
                if ((_filter == _HomeFilter.all ||
                        _filter == _HomeFilter.albums) &&
                    feed != null &&
                    feed.recentlyAddedAlbums.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Container(
                      padding: const EdgeInsets.only(bottom: 6),
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: AppTheme.hairline),
                        ),
                      ),
                      child: Text(
                        t('Recently Added'),
                        style: AppTheme.displayStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w400,
                          color: AppTheme.editorialPaper,
                          letterSpacing: -0.2,
                        ),
                      ),
                    ),
                  ),
                  _AlbumShelf(
                    albums: feed.recentlyAddedAlbums,
                    cardWidth: cardWidth,
                    onTap: widget.onOpenAlbum,
                  ),
                ],
              ]),
            ),
          ),
      ],
    );
  }

  Widget _buildQuickGrid(PlayerController ctrl, UiHomeFeed? feed) {
    final tiles = _buildQuickTiles(ctrl, feed);
    final entries = <Widget>[
      _QuickGridButton(
        title: t('Favorites'),
        leading: Container(
          width: 56,
          height: 56,
          decoration: const BoxDecoration(
            gradient: AppTheme.favoritesGradient,
          ),
          alignment: Alignment.center,
          child: const Icon(
            AppIcons.star,
            size: 22,
            color: AppTheme.editorialPaper,
          ),
        ),
        onTap: widget.onOpenFavorites,
      ),
      for (final tile in tiles)
        _QuickGridButton(
          title: tile.title,
          leading: tile.isAlbum
              ? CoverArt(
                  path: tile.cover,
                  size: 56,
                  borderRadius: 0,
                  iconSize: 20,
                )
              : (tile.playlist != null
                  ? PlaylistCoverWidget(
                      playlist: tile.playlist!,
                      size: 56,
                      borderRadius: 0,
                    )
                  : CoverArt(
                      path: tile.cover,
                      size: 56,
                      borderRadius: 0,
                      iconSize: 20,
                      fallbackIcon: AppIcons.queue,
                    )),
          onTap: () => tile.isAlbum
              ? widget.onOpenAlbum(tile.id)
              : widget.onOpenPlaylist(tile.id),
        ),
    ];

    final rows = <Widget>[];
    for (var i = 0; i < entries.length; i += 2) {
      rows.add(
        Row(
          children: [
            Expanded(child: entries[i]),
            const SizedBox(width: 8),
            Expanded(
              child: i + 1 < entries.length
                  ? entries[i + 1]
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
      if (i + 2 < entries.length) {
        rows.add(const SizedBox(height: 8));
      }
    }
    return Column(children: rows);
  }
}

class _StickyHomeBarDelegate extends SliverPersistentHeaderDelegate {
  const _StickyHomeBarDelegate({
    required this.height,
    required this.topInset,
    required this.child,
  });

  final double height;
  final double topInset;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox.expand(child: child);
  }

  @override
  bool shouldRebuild(covariant _StickyHomeBarDelegate oldDelegate) =>
      height != oldDelegate.height ||
      topInset != oldDelegate.topInset ||
      child != oldDelegate.child;
}

class _HomeChip extends StatelessWidget {
  const _HomeChip({
    required this.label,
    required this.onTap,
    this.active = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active
          ? AppTheme.accent500
          : AppTheme.zinc800.withValues(alpha: 0.90),
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? AppTheme.zinc950 : AppTheme.zinc100,
            ),
          ),
        ),
      ),
    );
  }
}

class _CircularProfileButton extends StatelessWidget {
  const _CircularProfileButton({
    required this.controller,
    required this.onTap,
  });

  final PlayerController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = controller.activeProfile;
    final name = (active?.name ?? t('Profile')).trim();
    final bgColor =
        active != null ? parseProfileColor(active.color) : AppTheme.accent500;

    return Tooltip(
      message: name,
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusXs)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          onTap: onTap,
          child: ProfileAvatar(
            profileId: active?.id.toInt() ?? 0,
            name: name,
            color: bgColor,
            size: 34,
          ),
        ),
      ),
    );
  }
}

class _QuickGridButton extends StatelessWidget {
  const _QuickGridButton({
    required this.title,
    required this.leading,
    required this.onTap,
  });

  final String title;
  final Widget leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: AppTheme.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 56,
            child: Row(
              children: [
                leading,
                const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.15,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc50,
                      ),
                    ),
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

class _AlbumShelf extends StatelessWidget {
  const _AlbumShelf({
    required this.albums,
    required this.cardWidth,
    required this.onTap,
  });

  final List<UiAlbumRow> albums;
  final double cardWidth;
  final ValueChanged<PlatformInt64> onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: cardWidth + 54,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: albums.length,
        separatorBuilder: (_, _) => const SizedBox(width: 14),
        itemBuilder: (context, i) {
          final album = albums[i];
          return GestureDetector(
            onTap: () => onTap(album.id),
            child: SizedBox(
              width: cardWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(color: AppTheme.hairline),
                    ),
                    child: CoverArt(
                      path: album.cover,
                      size: cardWidth,
                      borderRadius: 2,
                      iconSize: 36,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    album.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.zinc50,
                    ),
                  ),
                  if (album.albumArtist.isNotEmpty)
                    Text(
                      album.albumArtist,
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
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tab 2: Search (SearchTab.svelte parity)
// ---------------------------------------------------------------------------

class _BrowseCategory {
  const _BrowseCategory({
    required this.name,
    required this.subtitle,
    this.coverPath,
    this.isFallback = false,
  });

  final String name;
  final String subtitle;
  final String? coverPath;
  final bool isFallback;
}

class _SearchTab extends StatefulWidget {
  const _SearchTab({
    required this.controller,
    required this.initialQuery,
    this.queryNonce = 0,
    this.podcastFilter = false,
    required this.onOpenAlbum,
    required this.onOpenArtist,
    required this.onOpenPlaylist,
    this.onOpenPodcastShow,
    required this.onOpenGenre,
    required this.onOpenRecap,
  });

  final PlayerController controller;
  final String initialQuery;
  final int queryNonce;
  final bool podcastFilter;
  final ValueChanged<PlatformInt64> onOpenAlbum;
  final ValueChanged<String> onOpenArtist;
  final ValueChanged<PlatformInt64> onOpenPlaylist;
  final ValueChanged<PlatformInt64>? onOpenPodcastShow;
  final ValueChanged<String> onOpenGenre;
  final VoidCallback onOpenRecap;

  @override
  State<_SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<_SearchTab> {
  static const List<String> _defaultCategories = [
    'Electronic',
    'Rock',
    'Indie',
    'Pop',
    'Jazz',
    'Hip-Hop',
    'Ambient',
    'Classical',
    'Synthwave',
    'Lo-Fi',
  ];

  late final TextEditingController _searchCtrl = TextEditingController(
    text: widget.initialQuery,
  );
  Timer? _debounce;
  Timer? _suggestDebounce;
  Timer? _autoOnlineDebounce;
  List<UiGenreInfo> _genres = const [];
  SearchFilter _filter = SearchFilter.all;
  List<String> _suggestions = const [];
  int _suggestEpoch = 0;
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
    if (widget.podcastFilter) _filter = SearchFilter.podcasts;
    if (widget.initialQuery.isNotEmpty) {
      unawaited(_runSearch(widget.initialQuery.trim()));
    }
  }

  void _onControllerChanged() {
    final rev = widget.controller.libraryRevision;
    if (rev == _seenLibraryRevision) return;
    _seenLibraryRevision = rev;
    unawaited(_loadGenres());
    final q = _searchCtrl.text.trim();
    if (q.isNotEmpty) {
      unawaited(_runSearch(q));
    }
  }

  @override
  void didUpdateWidget(covariant _SearchTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _seenLibraryRevision = widget.controller.libraryRevision;
      widget.controller.addListener(_onControllerChanged);
    }
    if (widget.queryNonce != oldWidget.queryNonce) {
      final q = widget.initialQuery.trim();
      _searchCtrl.value = TextEditingValue(
        text: q,
        selection: TextSelection.collapsed(offset: q.length),
      );
      setState(() {
        _filter = widget.podcastFilter
            ? SearchFilter.podcasts
            : SearchFilter.all;
      });
      if (q.isNotEmpty) unawaited(_runSearch(q));
    } else if (widget.initialQuery != oldWidget.initialQuery &&
        widget.initialQuery != _searchCtrl.text) {
      _searchCtrl.text = widget.initialQuery;
      unawaited(_runSearch(widget.initialQuery.trim()));
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _debounce?.cancel();
    _suggestDebounce?.cancel();
    _autoOnlineDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadGenres() async {
    if (!widget.controller.initialized) return;
    try {
      final rows = await widget.controller.fetchGenres();
      if (!mounted) return;
      setState(() => _genres = rows);
    } catch (_) {}
  }

  void _onChanged(String value) {
    final trimmed = value.trim();
    setState(() {});
    _debounce?.cancel();
    _suggestDebounce?.cancel();
    _autoOnlineDebounce?.cancel();
    if (trimmed.isEmpty) {
      _searchEpoch++;
      _onlineSearchEpoch++;
      _suggestEpoch++;
      setState(() {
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
    _debounce = Timer(const Duration(milliseconds: 160), () {
      if (!mounted) return;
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

  Future<void> _runSearch(String query) async {
    final epoch = ++_searchEpoch;
    final ctrl = widget.controller;
    if (query.isEmpty || !ctrl.initialized) {
      if (!mounted) return;
      setState(() {
        _loadedQuery = query;
        _artists = const [];
        _albums = const [];
        _tracks = const [];
        _externalTracks = const [];
        _searchingExternal = false;
      });
      return;
    }

    try {
      final results = await Future.wait([
        ctrl.searchArtists(query, limit: 12)
            .catchError((_) => const <UiArtistRow>[]),
        ctrl.searchAlbums(query, limit: 12)
            .catchError((_) => const <UiAlbumRow>[]),
        ctrl.searchTracks(query, limit: 25)
            .catchError((_) => const <UiTrackRow>[]),
      ]);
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
    if (enabledProviders.isEmpty) return;

    if (mounted && epoch == _searchEpoch) {
      setState(() => _searchingExternal = true);
    }
    try {
      final extLists = await Future.wait([
        for (final p in enabledProviders)
          ctrl
              .searchExternalSource(p.id, query, limit: 15)
              .catchError((_) => const <UiExternalTrack>[]),
      ]);
      if (!mounted || epoch != _searchEpoch) return;
      setState(() {
        _externalTracks = [for (final list in extLists) ...list];
        _searchingExternal = false;
      });
    } catch (_) {
      if (!mounted || epoch != _searchEpoch) return;
      setState(() => _searchingExternal = false);
    }
  }

  void _clear() {
    _debounce?.cancel();
    _suggestDebounce?.cancel();
    _autoOnlineDebounce?.cancel();
    _searchCtrl.clear();
    _onChanged('');
  }

  Future<void> _runOnlineSearch([String? explicitQuery]) async {
    final query = (explicitQuery ?? _searchCtrl.text).trim();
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

  List<_BrowseCategory> _buildCategories(PlayerController ctrl) {
    if (_genres.isNotEmpty) {
      return [
        for (final g in _genres)
          _BrowseCategory(
            name: g.name,
            subtitle: g.trackCount == 1
                ? t('{n} track', {'n': g.trackCount})
                : t('{n} tracks', {'n': g.trackCount}),
            coverPath: g.coverPath,
          ),
      ];
    }

    final covers = <String>[];
    final feed = ctrl.homeFeed;
    if (feed != null) {
      for (final a in feed.recentlyPlayedAlbums) {
        if (a.cover != null && a.cover!.isNotEmpty) covers.add(a.cover!);
      }
      for (final a in feed.recentlyAddedAlbums) {
        if (a.cover != null && a.cover!.isNotEmpty) covers.add(a.cover!);
      }
    }
    for (var i = 0; i < math.min(ctrl.albumCount, 12); i++) {
      final a = ctrl.albumAt(i);
      if (a?.cover != null && a!.cover!.isNotEmpty) {
        covers.add(a.cover!);
      }
    }

    return [
      for (var i = 0; i < _defaultCategories.length; i++)
        _BrowseCategory(
          name: _defaultCategories[i],
          subtitle: t('Genre'),
          coverPath: covers.isNotEmpty ? covers[i % covers.length] : null,
          isFallback: true,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final topInset = MediaQuery.paddingOf(context).top;
    final query = _searchCtrl.text.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, topInset + 14, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  t('Search'),
                  style: AppTheme.displayStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w400,
                    color: AppTheme.editorialPaper,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              Material(
                color: AppTheme.zinc900,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                child: InkWell(
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  onTap: widget.onOpenRecap,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      border: Border.all(color: AppTheme.hairline),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          AppIcons.recap,
                          size: 15,
                          color: AppTheme.accent400,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          t('Recap'),
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.editorialPaper,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        // Crisp light search input bar (#F3F4F6 bg, #1A1C23 text, 8px radius)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Container(
            height: 46,
            decoration: BoxDecoration(
              color: AppTheme.zinc100,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Icon(
                  AppIcons.search,
                  size: 20,
                  color: AppTheme.zinc600,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: _onChanged,
                    onSubmitted: (_) => unawaited(_runOnlineSearch()),
                    style: const TextStyle(
                      fontSize: 15,
                      color: AppTheme.zinc900,
                    ),
                    cursorColor: AppTheme.zinc900,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      hintText: t('Songs, artists, albums or podcasts'),
                      hintStyle: const TextStyle(
                        fontSize: 15,
                        color: AppTheme.zinc500,
                      ),
                    ),
                  ),
                ),
                if (_searchCtrl.text.isNotEmpty)
                  IconButton(
                    tooltip: t('Clear search'),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 28,
                      minHeight: 28,
                    ),
                    icon: const Icon(
                      AppIcons.close,
                      size: 20,
                      color: AppTheme.zinc600,
                    ),
                    onPressed: _clear,
                  ),
              ],
            ),
          ),
        ),
        if (query.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _searchingOnline
                    ? null
                    : () => unawaited(_runOnlineSearch(query)),
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                  disabledBackgroundColor: AppTheme.zinc800,
                  disabledForegroundColor: AppTheme.zinc400,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  minimumSize: const Size(0, 36),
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
          ),
        if (query.isNotEmpty) ...[
          SearchSuggestionsBar(
            suggestions: _suggestions,
            onSelect: (q) {
              _searchCtrl.value = TextEditingValue(
                text: q,
                selection: TextSelection.collapsed(offset: q.length),
              );
              _onChanged(q);
              unawaited(_runOnlineSearch(q));
            },
          ),
          SearchFilterBar(
            selected: _filter,
            onChanged: (f) => setState(() => _filter = f),
          ),
        ],
        Expanded(
          child: query.isEmpty
              ? _buildBrowseAll(context, ctrl)
              : _buildSearchResults(context, ctrl, query),
        ),
      ],
    );
  }

  Widget _buildBrowseAll(BuildContext context, PlayerController ctrl) {
    final categories = _buildCategories(ctrl);
    return ListView(
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        mobileBottomClearance(context, ctrl),
      ),
      children: [
        ValueListenableBuilder<List<String>>(
          valueListenable: SearchHistoryStore.items,
          builder: (context, history, _) {
            if (history.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        t('Recent searches'),
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.zinc100,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => unawaited(SearchHistoryStore.clear()),
                        child: Text(
                          t('Clear'),
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final q in history)
                    InkWell(
                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      onTap: () {
                        _searchCtrl.text = q;
                        _searchCtrl.selection = TextSelection.collapsed(
                          offset: q.length,
                        );
                        _onChanged(q);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 7,
                          horizontal: 2,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              AppIcons.search,
                              size: 16,
                              color: AppTheme.zinc500,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                q,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  color: AppTheme.zinc200,
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              tooltip: t('Remove from history'),
                              icon: const Icon(
                                AppIcons.close,
                                size: 15,
                                color: AppTheme.zinc500,
                              ),
                              onPressed: () =>
                                  unawaited(SearchHistoryStore.remove(q)),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            t('Browse all'),
            style: AppTheme.displayStyle(
              fontSize: 22,
              color: AppTheme.editorialPaper,
            ),
          ),
        ),
        GridView.builder(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisExtent: 94,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
          ),
          itemCount: categories.length,
          itemBuilder: (context, index) {
            final cat = categories[index];
            return GenreBrowseCard(
              name: cat.name,
              subtitle: cat.subtitle,
              coverPath: cat.coverPath,
              compact: true,
              onTap: () {
                if (cat.isFallback) {
                  _searchCtrl.text = cat.name;
                  _onChanged(cat.name);
                  unawaited(_runOnlineSearch(cat.name));
                } else {
                  widget.onOpenGenre(cat.name);
                }
              },
            );
          },
        ),
      ],
    );
  }

  Widget _buildSearchResults(
    BuildContext context,
    PlayerController ctrl,
    String query,
  ) {
    final matchingPlaylists = filterLocalPlaylists(ctrl.playlists, query);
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
    final hasExternalSection = showSongs &&
        (ctrl.hasEnabledSourceProviders ||
            _externalTracks.isNotEmpty ||
            _searchingExternal);
    final hasOnlineSection =
        _searchingOnline || _onlineError != null || _onlineQuery.isNotEmpty;

    return ListView(
      padding: EdgeInsets.only(bottom: mobileBottomClearance(context, ctrl)),
      children: [
        if (_filter != SearchFilter.podcasts) ...[
        if (!hasVisibleLocal && _loadedQuery == query)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Text(
              t('No matches in your library.'),
              style: const TextStyle(
                fontSize: 13.5,
                color: AppTheme.zinc400,
              ),
            ),
          ),
        if (showArtists && _artists.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              t('Artists'),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc50,
              ),
            ),
          ),
          SizedBox(
            height: 124,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _artists.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final ar = _artists[i];
                return GestureDetector(
                  onTap: () => widget.onOpenArtist(ar.name),
                  child: SizedBox(
                    width: 96,
                    child: Column(
                      children: [
                        ClipOval(
                          child: CoverArt(
                            path: ar.cover,
                            size: 92,
                            borderRadius: 0,
                            iconSize: 32,
                            fallbackIcon: AppIcons.artists,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          ar.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.zinc50,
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
        if (showAlbums && _albums.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              t('Albums'),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc50,
              ),
            ),
          ),
          SizedBox(
            height: 158,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _albums.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final a = _albums[i];
                return GestureDetector(
                  onTap: () => widget.onOpenAlbum(a.id),
                  child: SizedBox(
                    width: 112,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CoverArt(
                          path: a.cover,
                          size: 112,
                          borderRadius: AppTheme.radiusXs,
                          iconSize: 32,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          a.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.zinc50,
                          ),
                        ),
                        Text(
                          a.albumArtist,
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
                );
              },
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (showPlaylists && matchingPlaylists.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              t('Playlists'),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc50,
              ),
            ),
          ),
          SizedBox(
            height: 158,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: matchingPlaylists.length,
              separatorBuilder: (_, _) => const SizedBox(width: 12),
              itemBuilder: (context, i) {
                final pl = matchingPlaylists[i];
                final subtitle = pl.trackCount == 1
                    ? t('{n} track', {'n': pl.trackCount})
                    : t('{n} tracks', {'n': pl.trackCount});
                return GestureDetector(
                  onTap: () => widget.onOpenPlaylist(pl.id),
                  child: SizedBox(
                    width: 112,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CoverArt(
                          path: pl.cover,
                          size: 112,
                          borderRadius: AppTheme.radiusXs,
                          iconSize: 32,
                          fallbackIcon: AppIcons.queue,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          pl.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.zinc50,
                          ),
                        ),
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
                );
              },
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (showSongs && _tracks.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              t('Songs'),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc50,
              ),
            ),
          ),
          for (var i = 0; i < _tracks.length; i++)
            MobileTrackTile(
              controller: ctrl,
              track: _tracks[i],
              onTap: () => ctrl.playTracks(
                _tracks.map((tr) => tr.path).toList(),
                i,
              ),
              onOpenArtist: widget.onOpenArtist,
              onOpenAlbum: widget.onOpenAlbum,
            ),
        ],
        ],
        if (_filter == SearchFilter.all ||
            _filter == SearchFilter.podcasts)
          PodcastSearchResults(
            controller: ctrl,
            query: query,
            onOpenPodcastShow: widget.onOpenPodcastShow,
            embeddedMobile: true,
          ),
        if (_filter != SearchFilter.podcasts && hasExternalSection) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
            child: Text(
              t('External Sources'),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc50,
              ),
            ),
          ),
          if (_searchingExternal)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                t('Searching...'),
                style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
              ),
            )
          else if (_externalTracks.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                t('No matching tracks found.'),
                style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
              ),
            )
          else
            for (final tr in _externalTracks)
              SwipeToQueueTile(
                onAddToQueue: () => ctrl.enqueueExternalTrack(tr),
                child: ListTile(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                leading: Container(
                  width: 44,
                  height: 44,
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
                    fontSize: 14,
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
                trailing: ctrl.isLoadingExternalTrack(tr)
                    ? const Padding(
                        padding: EdgeInsets.all(10),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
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
              ),
        ],
        if (_filter != SearchFilter.podcasts && hasOnlineSection) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              t('Online'),
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppTheme.zinc50,
              ),
            ),
          ),
          if (_searchingOnline)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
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
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: OnlineErrorBanner(
                message: _onlineError!,
                onRetry: _onlineQuery.isNotEmpty
                    ? () => unawaited(_runOnlineSearch(_onlineQuery))
                    : null,
              ),
            )
          else if (!((showArtists && _onlineArtists.isNotEmpty) ||
              (showAlbums &&
                  _onlineAlbums.any((a) => !isOnlinePlaylist(a))) ||
              (showPlaylists && _onlineAlbums.any(isOnlinePlaylist)) ||
              (showSongs && _onlineTracks.isNotEmpty)))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                t('No matching tracks found.'),
                style: const TextStyle(
                  fontSize: 13.5,
                  color: AppTheme.zinc400,
                ),
              ),
            )
          else ...[
            if (showArtists && _onlineArtists.isNotEmpty)
              OnlineArtistsShelf(
                artists: _onlineArtists,
                onOpenArtist: widget.onOpenArtist,
              ),
            if (showAlbums &&
                _onlineAlbums.any((a) => !isOnlinePlaylist(a))) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  t('Online Albums'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc200,
                  ),
                ),
              ),
              Builder(
                builder: (context) {
                  final onlineAlbumsOnly = _onlineAlbums
                      .where((a) => !isOnlinePlaylist(a))
                      .toList();
                  return SizedBox(
                    height: 164,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: onlineAlbumsOnly.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, i) {
                        final album = onlineAlbumsOnly[i];
                        return GestureDetector(
                          onTap: () => unawaited(
                            showOnlineAlbumModal(
                              context,
                              controller: ctrl,
                              album: album,
                            ),
                          ),
                          child: SizedBox(
                            width: 112,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                OnlineCoverArt(
                                  coverUrl: album.coverUrl,
                                  coverPath: album.cover,
                                  size: 112,
                                  borderRadius: AppTheme.radiusXs,
                                  iconSize: 32,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  album.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: AppTheme.zinc50,
                                  ),
                                ),
                                Text(
                                  album.artist.isNotEmpty
                                      ? album.artist
                                      : t('Unknown Artist'),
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
                        );
                      },
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
            ],
            if (showPlaylists && _onlineAlbums.any(isOnlinePlaylist)) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  t('Online Playlists'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc200,
                  ),
                ),
              ),
              Builder(
                builder: (context) {
                  final onlinePlaylistsOnly =
                      _onlineAlbums.where(isOnlinePlaylist).toList();
                  return SizedBox(
                    height: 164,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: onlinePlaylistsOnly.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (context, i) {
                        final pl = onlinePlaylistsOnly[i];
                        return GestureDetector(
                          onTap: () => unawaited(
                            showOnlineAlbumModal(
                              context,
                              controller: ctrl,
                              album: pl,
                            ),
                          ),
                          child: SizedBox(
                            width: 112,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                OnlineCoverArt(
                                  coverUrl: pl.coverUrl,
                                  coverPath: pl.cover,
                                  size: 112,
                                  borderRadius: AppTheme.radiusXs,
                                  iconSize: 32,
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  pl.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: AppTheme.zinc50,
                                  ),
                                ),
                                Text(
                                  pl.artist.isNotEmpty
                                      ? pl.artist
                                      : t('Playlists'),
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
                        );
                      },
                    ),
                  );
                },
              ),
              const SizedBox(height: 14),
            ],
            if (showSongs && _onlineTracks.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  t('Online Songs'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc200,
                  ),
                ),
              ),
              for (var i = 0; i < _onlineTracks.length; i++)
                Builder(
                  builder: (context) {
                    final track = _onlineTracks[i];
                    final downloading = _downloadingTrackIds.contains(track.id);
                    final artist = track.artist.isNotEmpty
                        ? track.artist
                        : t('Unknown Artist');
                    final duration = track.durationSeconds != null
                        ? ' · ${formatDuration(track.durationSeconds)}'
                        : '';
                    return SwipeToQueueTile(
                      onAddToQueue: () => ctrl.enqueueOnlineTrack(track),
                      child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 2,
                      ),
                      leading: OnlineCoverArt(
                        coverUrl: track.coverUrl,
                        coverPath: track.cover,
                        size: 44,
                        borderRadius: AppTheme.radiusXs,
                        iconSize: 20,
                        fallbackIcon: AppIcons.songs,
                      ),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: AppTheme.zinc100,
                              ),
                            ),
                          ),
                          if (track.inLibrary) ...[
                            const SizedBox(width: 6),
                            const InLibraryBadge(),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        '$artist$duration',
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
                          IconButton(
                            tooltip: t('Download Track'),
                            icon: downloading
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    AppIcons.download,
                                    size: 20,
                                    color: AppTheme.zinc300,
                                  ),
                            onPressed: downloading
                                ? null
                                : () => unawaited(_downloadOnlineTrack(track)),
                          ),
                          OnlineTrackQueueMenu.online(
                            controller: ctrl,
                            track: track,
                          ),
                        ],
                      ),
                      onTap: () => unawaited(
                        ctrl.playOnlineTracks(_onlineTracks, startIndex: i),
                      ),
                    ),
                    );
                  },
                ),
            ],
          ],
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Tab 3: Library (LibraryTab.svelte parity)
// ---------------------------------------------------------------------------

class _LibraryEntry {
  const _LibraryEntry({
    required this.key,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.pinned,
    required this.onTap,
    this.cover,
    this.playlist,
  });

  final String key;
  final String kind; // 'favorites' | 'playlist' | 'album' | 'artist'
  final String title;
  final String subtitle;
  final bool pinned;
  final VoidCallback onTap;
  final String? cover;
  final UiPlaylistInfo? playlist;
}

class _LibraryTab extends StatefulWidget {
  const _LibraryTab({
    super.key,
    required this.controller,
    required this.onOpenPlaylist,
    required this.onOpenAlbum,
    required this.onOpenArtist,
    required this.onOpenFavorites,
    required this.onOpenSongs,
    required this.onOpenSettings,
    required this.onOpenFolders,
    required this.onOpenOffline,
    required this.onOpenDownloads,
    required this.onOpenSources,
    required this.onSearchPodcasts,
  });

  final PlayerController controller;
  final ValueChanged<PlatformInt64> onOpenPlaylist;
  final ValueChanged<PlatformInt64> onOpenAlbum;
  final ValueChanged<String> onOpenArtist;
  final VoidCallback onOpenFavorites;
  final VoidCallback onOpenSongs;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenFolders;
  final VoidCallback onOpenOffline;
  final VoidCallback onOpenDownloads;
  final VoidCallback onOpenSources;
  final ValueChanged<String> onSearchPodcasts;

  @override
  State<_LibraryTab> createState() => _LibraryTabState();
}

class _LibraryTabState extends State<_LibraryTab> {
  _LibraryFilter _filter = _LibraryFilter.all;
  _LibrarySort _sort = _LibrarySort.recents;
  bool _gridView = true;
  bool _searching = false;
  bool _wasKeyboardOpen = false;
  final TextEditingController _filterCtrl = TextEditingController();
  final FocusNode _filterFocus = FocusNode();

  @override
  void dispose() {
    _filterFocus.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }

  void _closeSearchIfEmpty() {
    _filterFocus.unfocus();
    if (_searching && _filterCtrl.text.trim().isEmpty) {
      setState(() => _searching = false);
    }
  }

  void _toggleFilter(_LibraryFilter next) {
    setState(() {
      _filter = _filter == next ? _LibraryFilter.all : next;
    });
  }

  void showPodcasts() {
    if (!mounted) return;
    _filterFocus.unfocus();
    setState(() {
      _filter = _LibraryFilter.podcasts;
      _searching = false;
    });
  }

  Future<void> _openCreateSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: AppTheme.zinc900,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.radiusSm)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(
                  AppIcons.playlistAdd,
                  color: AppTheme.zinc100,
                ),
                title: Text(
                  t('New Playlist'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc50,
                  ),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_createPlaylist());
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.file_open_rounded,
                  color: AppTheme.zinc100,
                ),
                title: Text(
                  t('Import M3U Playlist'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc50,
                  ),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_importM3u());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _createPlaylist() async {
    final name = await showTextPromptDialog(
      context: context,
      title: t('Create Playlist'),
      hintText: t('Playlist name'),
      confirmLabel: t('Create'),
    );
    if (name == null) return;
    final created = await widget.controller.createPlaylist(name);
    if (created != null && mounted) {
      widget.onOpenPlaylist(created.id);
    }
  }

  Future<void> _importM3u() async {
    final imported = await showPlaylistImportDialog(
      context: context,
      controller: widget.controller,
    );
    if (imported != null && mounted) {
      widget.onOpenPlaylist(imported.id);
    }
  }

  List<_LibraryEntry> _buildItems(PlayerController ctrl) {
    final out = <_LibraryEntry>[];
    final q = _filterCtrl.text.trim().toLowerCase();
    bool matches(String text, [String sub = '']) =>
        q.isEmpty ||
        text.toLowerCase().contains(q) ||
        sub.toLowerCase().contains(q);

    if (_filter == _LibraryFilter.all || _filter == _LibraryFilter.playlists) {
      if (matches(t('Favorites'), 'Playlist')) {
        out.add(
          _LibraryEntry(
            key: 'favorites',
            kind: 'favorites',
            title: t('Favorites'),
            subtitle: '${ctrl.favoriteCount} tracks',
            pinned: true,
            onTap: widget.onOpenFavorites,
          ),
        );
      }
    }

    if (_filter == _LibraryFilter.all || _filter == _LibraryFilter.playlists) {
      for (final pl in ctrl.playlists) {
        if (!matches(pl.name, 'Playlist')) continue;
        out.add(
          _LibraryEntry(
            key: 'playlist:${pl.id}',
            kind: 'playlist',
            title: pl.name,
            subtitle: 'Playlist · ${pl.trackCount} tracks',
            pinned: ctrl.isPinned('playlist', pl.id),
            cover: pl.cover,
            playlist: pl,
            onTap: () => widget.onOpenPlaylist(pl.id),
          ),
        );
      }
    }

    if (_filter == _LibraryFilter.all || _filter == _LibraryFilter.albums) {
      for (var i = 0; i < ctrl.albumCount; i++) {
        final a = ctrl.albumAt(i);
        if (a == null) continue;
        if (!matches(a.title, a.albumArtist)) continue;
        out.add(
          _LibraryEntry(
            key: 'album:${a.id}',
            kind: 'album',
            title: a.title,
            subtitle: 'Album · ${a.albumArtist}',
            pinned: ctrl.isPinned('album', a.id),
            cover: a.cover,
            onTap: () => widget.onOpenAlbum(a.id),
          ),
        );
      }
    }

    if (_filter == _LibraryFilter.all || _filter == _LibraryFilter.artists) {
      for (var i = 0; i < ctrl.artistCount; i++) {
        final ar = ctrl.artistAt(i);
        if (ar == null) continue;
        if (!matches(ar.name, 'Artist')) continue;
        out.add(
          _LibraryEntry(
            key: 'artist:${ar.name}',
            kind: 'artist',
            title: ar.name,
            subtitle: t('Artist'),
            pinned: false,
            cover: ar.cover,
            onTap: () => widget.onOpenArtist(ar.name),
          ),
        );
      }
    }

    if (_sort == _LibrarySort.alpha) {
      out.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      int rank(_LibraryEntry e) {
        if (e.kind == 'favorites') return 0;
        if (e.pinned) return 1;
        if (e.kind == 'playlist') return 2;
        if (e.kind == 'album') return 3;
        return 4;
      }

      out.sort((a, b) => rank(a).compareTo(rank(b)));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final topInset = MediaQuery.paddingOf(context).top;
    final sourcesEnabled = ctrl.hasEnabledSourceProviders;
    final items = _buildItems(ctrl);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Editorial "Your Library" header (flush-left, no cramped leading icon)
        Padding(
          padding: EdgeInsets.fromLTRB(16, topInset + 14, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('Your Library'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.displayStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w400,
                        color: AppTheme.editorialPaper,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: t('Search your library'),
                    icon: const Icon(
                      AppIcons.search,
                      size: 22,
                      color: AppTheme.zinc200,
                    ),
                    onPressed: () {
                      setState(() {
                        _searching = !_searching;
                        if (!_searching) _filterCtrl.clear();
                      });
                    },
                  ),
                  IconButton(
                    tooltip: t('Create'),
                    icon: const Icon(
                      AppIcons.plus,
                      size: 24,
                      color: AppTheme.zinc200,
                    ),
                    onPressed: _openCreateSheet,
                  ),
                  IconButton(
                    tooltip: t('Settings'),
                    icon: const Icon(
                      AppIcons.settings,
                      size: 21,
                      color: AppTheme.zinc400,
                    ),
                    onPressed: widget.onOpenSettings,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // 4 core library filter chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (_filter != _LibraryFilter.all) ...[
                      GestureDetector(
                        onTap: () =>
                            setState(() => _filter = _LibraryFilter.all),
                        child: Container(
                          width: 32,
                          height: 32,
                          margin: const EdgeInsets.only(right: 8),
                          decoration: const BoxDecoration(
                            color: AppTheme.zinc800,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            AppIcons.close,
                            size: 16,
                            color: AppTheme.zinc200,
                          ),
                        ),
                      ),
                    ],
                    _HomeChip(
                      label: 'Playlists',
                      active: _filter == _LibraryFilter.playlists,
                      onTap: () => _toggleFilter(_LibraryFilter.playlists),
                    ),
                    const SizedBox(width: 8),
                    _HomeChip(
                      label: t('Albums'),
                      active: _filter == _LibraryFilter.albums,
                      onTap: () => _toggleFilter(_LibraryFilter.albums),
                    ),
                    const SizedBox(width: 8),
                    _HomeChip(
                      label: t('Artists'),
                      active: _filter == _LibraryFilter.artists,
                      onTap: () => _toggleFilter(_LibraryFilter.artists),
                    ),
                    const SizedBox(width: 8),
                    _HomeChip(
                      label: t('Songs'),
                      active: _filter == _LibraryFilter.songs,
                      onTap: () => _toggleFilter(_LibraryFilter.songs),
                    ),
                    const SizedBox(width: 8),
                    _HomeChip(
                      label: t('Podcasts'),
                      active: _filter == _LibraryFilter.podcasts,
                      onTap: () => _toggleFilter(_LibraryFilter.podcasts),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        if (_searching)
          Builder(
            builder: (context) {
              final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
              if (_wasKeyboardOpen && !keyboardOpen) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _closeSearchIfEmpty();
                });
              }
              _wasKeyboardOpen = keyboardOpen;
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Container(
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppTheme.zinc800.withValues(alpha: 0.90),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      const Icon(
                        AppIcons.search,
                        size: 18,
                        color: AppTheme.zinc400,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _filterCtrl,
                          focusNode: _filterFocus,
                          autofocus: true,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _closeSearchIfEmpty(),
                          onTapOutside: (_) => _closeSearchIfEmpty(),
                          style: const TextStyle(
                            fontSize: 14,
                            color: AppTheme.zinc100,
                          ),
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                            hintText: t('Filter your library...'),
                            hintStyle: const TextStyle(
                              fontSize: 14,
                              color: AppTheme.zinc400,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: t('Close'),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        icon: const Icon(
                          AppIcons.close,
                          size: 16,
                          color: AppTheme.zinc400,
                        ),
                        onPressed: () {
                          if (_filterCtrl.text.isNotEmpty) {
                            _filterCtrl.clear();
                            setState(() {});
                          } else {
                            _filterFocus.unfocus();
                            setState(() => _searching = false);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              );
            },
          ),

        if (_filter == _LibraryFilter.podcasts)
          Expanded(
            child: PodcastsView(
              controller: ctrl,
              embeddedMobile: true,
              onSearch: widget.onSearchPodcasts,
            ),
          )
        else if (_filter == _LibraryFilter.songs)
          Expanded(
            child: ctrl.trackCount == 0
                ? Center(
                    child: Text(
                      t('No songs in library yet.'),
                      style: const TextStyle(color: AppTheme.zinc400),
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.only(
                      bottom: mobileBottomClearance(context, ctrl),
                    ),
                    itemCount: ctrl.trackCount,
                    itemBuilder: (context, index) {
                      final tr = ctrl.trackAt(index);
                      if (tr == null) return const SizedBox(height: 64);
                      return MobileTrackTile(
                        controller: ctrl,
                        track: tr,
                        onTap: () => ctrl.playAllFromSearch(index),
                        onOpenArtist: widget.onOpenArtist,
                        onOpenAlbum: widget.onOpenAlbum,
                      );
                    },
                  ),
          )
        else
          Expanded(
            child: CustomScrollView(
              slivers: [
                if (_filter == _LibraryFilter.all && !_searching)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _LibraryQuickAction(
                              icon: AppIcons.folder,
                              label: t('Folders'),
                              onTap: widget.onOpenFolders,
                            ),
                            const SizedBox(width: 8),
                            _LibraryQuickAction(
                              icon: AppIcons.cloud,
                              label: t('Offline'),
                              onTap: widget.onOpenOffline,
                            ),
                            if (!AndroidPlatformBridge.isAndroid ||
                                ctrl.downloads.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              _LibraryQuickAction(
                                icon: AppIcons.download,
                                label: t('Downloads'),
                                badgeCount: ctrl.failedDownloadCount > 0
                                    ? ctrl.failedDownloadCount
                                    : ctrl.activeDownloadCount,
                                badgeError: ctrl.failedDownloadCount > 0,
                                onTap: widget.onOpenDownloads,
                              ),
                            ],
                            if (sourcesEnabled) ...[
                              const SizedBox(width: 8),
                              _LibraryQuickAction(
                                icon: AppIcons.sources,
                                label: t('Sources'),
                                onTap: widget.onOpenSources,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                // Sort + Grid/List toggle bar
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 10, 6),
                    child: Row(
                      children: [
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() {
                            _sort = _sort == _LibrarySort.recents
                                ? _LibrarySort.alpha
                                : _LibrarySort.recents;
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                const Icon(
                                  AppIcons.sort,
                                  size: 18,
                                  color: AppTheme.zinc300,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _sort == _LibrarySort.recents
                                      ? t('Recents')
                                      : t('Alphabetical'),
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: AppTheme.zinc200,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          tooltip: _gridView ? 'List view' : 'Grid view',
                          icon: Icon(
                            _gridView ? AppIcons.list : AppIcons.grid,
                            size: 20,
                            color: AppTheme.zinc200,
                          ),
                          onPressed: () =>
                              setState(() => _gridView = !_gridView),
                        ),
                      ],
                    ),
                  ),
                ),
                if (items.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Text(
                        _filterCtrl.text.trim().isNotEmpty
                            ? 'No results for "${_filterCtrl.text.trim()}"'
                            : t('Your library is empty.'),
                        style: const TextStyle(
                          fontSize: 14,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ),
                  )
                else if (_gridView)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      4,
                      16,
                      mobileBottomClearance(context, ctrl),
                    ),
                    sliver: SliverGrid(
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 16,
                        childAspectRatio: 0.72,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) =>
                            _LibraryGridTile(entry: items[index]),
                        childCount: items.length,
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.only(
                      bottom: mobileBottomClearance(context, ctrl),
                    ),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) =>
                            _LibraryListTile(entry: items[index]),
                        childCount: items.length,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _LibraryQuickAction extends StatelessWidget {
  const _LibraryQuickAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.badgeCount = 0,
    this.badgeError = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int badgeCount;
  final bool badgeError;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.hairline),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: AppTheme.zinc300),
              const SizedBox(width: 7),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.zinc100,
                ),
              ),
              if (badgeCount > 0) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: badgeError
                        ? Colors.redAccent.withValues(alpha: 0.22)
                        : AppTheme.accent500.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                  child: Text(
                    badgeError ? '$badgeCount!' : '$badgeCount',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: badgeError
                          ? Colors.redAccent
                          : AppTheme.accent400,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LibraryGridTile extends StatelessWidget {
  const _LibraryGridTile({required this.entry});

  final _LibraryEntry entry;

  @override
  Widget build(BuildContext context) {
    Widget artwork;
    if (entry.kind == 'favorites') {
      artwork = AspectRatio(
        aspectRatio: 1,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(2),
            gradient: AppTheme.favoritesGradient,
            border: Border.all(color: AppTheme.hairline),
          ),
          alignment: Alignment.center,
          child: const Icon(
            AppIcons.star,
            size: 32,
            color: AppTheme.editorialPaper,
          ),
        ),
      );
    } else if (entry.kind == 'playlist' && entry.playlist != null) {
      artwork = AspectRatio(
        aspectRatio: 1,
        child: PlaylistCoverWidget(
          playlist: entry.playlist!,
          borderRadius: AppTheme.radiusXs,
        ),
      );
    } else if (entry.kind == 'artist') {
      artwork = AspectRatio(
        aspectRatio: 1,
        child: ClipOval(
          child: CoverArt(
            path: entry.cover,
            borderRadius: 0,
            iconSize: 28,
            fallbackIcon: AppIcons.artists,
          ),
        ),
      );
    } else {
      artwork = AspectRatio(
        aspectRatio: 1,
        child: CoverArt(
          path: entry.cover,
          borderRadius: AppTheme.radiusXs,
          iconSize: 28,
        ),
      );
    }

    return GestureDetector(
      onTap: entry.onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          artwork,
          const SizedBox(height: 6),
          Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: entry.kind == 'favorites'
                  ? AppTheme.accent400
                  : AppTheme.zinc50,
            ),
          ),
          Text(
            entry.subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 11,
              color: AppTheme.zinc400,
            ),
          ),
        ],
      ),
    );
  }
}

class _LibraryListTile extends StatelessWidget {
  const _LibraryListTile({required this.entry});

  final _LibraryEntry entry;

  @override
  Widget build(BuildContext context) {
    Widget leading;
    if (entry.kind == 'favorites') {
      leading = Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(2),
          gradient: AppTheme.favoritesGradient,
          border: Border.all(color: AppTheme.hairline),
        ),
        alignment: Alignment.center,
        child: const Icon(
          AppIcons.star,
          size: 20,
          color: AppTheme.editorialPaper,
        ),
      );
    } else if (entry.kind == 'playlist' && entry.playlist != null) {
      leading = PlaylistCoverWidget(
        playlist: entry.playlist!,
        size: 52,
        borderRadius: AppTheme.radiusXs,
      );
    } else if (entry.kind == 'artist') {
      leading = ClipOval(
        child: CoverArt(
          path: entry.cover,
          size: 52,
          borderRadius: 0,
          iconSize: 22,
          fallbackIcon: AppIcons.artists,
        ),
      );
    } else {
      leading = CoverArt(
        path: entry.cover,
        size: 52,
        borderRadius: AppTheme.radiusXs,
        iconSize: 22,
      );
    }

    return InkWell(
      onTap: entry.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: entry.kind == 'favorites'
                          ? AppTheme.accent400
                          : AppTheme.zinc50,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    entry.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ],
              ),
            ),
            if (entry.pinned)
              const Icon(
                AppIcons.pin,
                size: 16,
                color: AppTheme.accent400,
              ),
          ],
        ),
      ),
    );
  }
}
