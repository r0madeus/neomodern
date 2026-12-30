import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/albums_view.dart';
import 'package:neomodern/ui/artists_view.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/favorites_view.dart';
import 'package:neomodern/ui/home_view.dart';
import 'package:neomodern/ui/mobile/mobile_shell.dart';
import 'package:neomodern/ui/player_bar.dart';
import 'package:neomodern/ui/playlist_import_dialog.dart';
import 'package:neomodern/ui/playlists_view.dart';
import 'package:neomodern/ui/podcasts_view.dart';
import 'package:neomodern/ui/profiles_dialog.dart';
import 'package:neomodern/ui/recap_view.dart';
import 'package:neomodern/ui/right_panel.dart';
import 'package:neomodern/ui/search_view.dart';
import 'package:neomodern/ui/settings_view.dart';
import 'package:neomodern/ui/shortcuts_dialog.dart';
import 'package:neomodern/ui/songs_view.dart';
import 'package:neomodern/ui/sources_view.dart';
import 'package:neomodern/ui/track_menu.dart';
import 'package:neomodern/ui/welcome_dialog.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';
import 'package:neomodern/ui/downloads_view.dart';
import 'package:neomodern/ui/folders_view.dart';
import 'package:neomodern/ui/offline_cache_playlist_view.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';
import 'package:neomodern/ui/widgets/neomodern_logo.dart';
import 'package:neomodern/ui/widgets/open_audio_files.dart';
import 'package:neomodern/ui/widgets/profile_avatar.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';
import 'package:neomodern/ui/widgets/update_banner.dart';

enum NavTab {
  home,
  songs,
  albums,
  artists,
  folders,
  offlineCache,
  downloads,
  search,
  podcasts,
  sources,
  recap,
  settings,
  favorites,
  playlist,
}

typedef NeoModernShell = AppShell;

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const double _collapsedWidth = 68.0;
  static const double _collapseThreshold = 125.0;

  NavTab _tab = NavTab.home;
  int _tabDirection = 1;
  NavTab _lastLibraryTab = NavTab.songs;
  PlatformInt64? _selectedPlaylistId;

  static bool _isLibraryTab(NavTab tab) => switch (tab) {
    NavTab.songs ||
    NavTab.albums ||
    NavTab.artists ||
    NavTab.podcasts ||
    NavTab.folders ||
    NavTab.offlineCache ||
    NavTab.downloads ||
    NavTab.sources => true,
    _ => false,
  };

  PlatformInt64? _externalAlbumId;
  int _externalAlbumNonce = 0;

  String? _externalArtistName;
  int _externalArtistNonce = 0;

  PlatformInt64? _externalPodcastFeedId;
  int _externalPodcastNonce = 0;

  /// Detail page state reported by AlbumsView / ArtistsView (covers opening
  /// a detail from inside the grid/list as well as external navigation).
  bool _albumsDetailOpen = false;
  bool _artistsDetailOpen = false;

  int _searchFocusNonce = 0;
  String _searchExternalQuery = '';
  int _searchExternalNonce = 0;
  bool _searchExternalPodcastsOnly = false;

  bool _sidebarCollapsed = false;
  bool _draggingSidebar = false;
  double? _sidebarDragRawWidth;

  bool _rightPanelOpen = false;
  RightPanelTab _rightPanelTab = RightPanelTab.nowPlaying;
  bool _welcomeChecked = false;
  final Set<NavTab> _visitedTabs = {NavTab.home};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_maybePromptWelcome);
    _maybePromptWelcome();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_maybePromptWelcome);
    super.dispose();
  }

  void _maybePromptWelcome() {
    final ctrl = widget.controller;
    if (_welcomeChecked || !ctrl.initialized) return;
    _welcomeChecked = true;
    if (ctrl.folders.isEmpty &&
        !ctrl.welcomeDismissed &&
        !ctrl.isProfileLocked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(showWelcomeDialog(context: context, controller: ctrl));
      });
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final keys = HardwareKeyboard.instance;
    final ctrlOrMeta = keys.isControlPressed || keys.isMetaPressed;
    if (ctrlOrMeta && event.logicalKey == LogicalKeyboardKey.keyK) {
      setState(() {
        _tab = NavTab.search;
        _searchFocusNonce++;
      });
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta && event.logicalKey == LogicalKeyboardKey.keyO) {
      unawaited(pickAndOpenAudioFiles(context, widget.controller));
      return KeyEventResult.handled;
    }

    final primary = FocusManager.instance.primaryFocus;
    final primaryContext = primary?.context;
    final isTyping = primaryContext != null &&
        (primaryContext.widget is EditableText ||
            primaryContext.findAncestorStateOfType<EditableTextState>() !=
                null);
    if (isTyping) {
      return KeyEventResult.ignored;
    }

    if (ctrlOrMeta && event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.controller.previous();
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta && event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.controller.next();
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta && event.logicalKey == LogicalKeyboardKey.arrowUp) {
      final nextVol = (widget.controller.snapshot.volume + 5).clamp(0.0, 100.0);
      widget.controller.setVolume(nextVol);
      return KeyEventResult.handled;
    }
    if (ctrlOrMeta && event.logicalKey == LogicalKeyboardKey.arrowDown) {
      final nextVol = (widget.controller.snapshot.volume - 5).clamp(0.0, 100.0);
      widget.controller.setVolume(nextVol);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      widget.controller.togglePause();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      widget.controller.seekRelative(-5);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      widget.controller.seekRelative(5);
      return KeyEventResult.handled;
    }
    if (!ctrlOrMeta && !keys.isAltPressed) {
      if (event.logicalKey == LogicalKeyboardKey.keyM) {
        widget.controller.toggleMute();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyS) {
        widget.controller.toggleShuffle();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyR) {
        widget.controller.cycleRepeat();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.f1 ||
          event.character == '?') {
        unawaited(showShortcutsDialog(context));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void _openAlbum(PlatformInt64 albumId) {
    setState(() {
      _tab = NavTab.albums;
      _externalAlbumId = albumId;
      _externalAlbumNonce++;
    });
  }

  void _openArtist(String name) {
    setState(() {
      _tab = NavTab.artists;
      _externalArtistName = name;
      _externalArtistNonce++;
    });
  }

  void _openPlaylist(PlatformInt64 id) {
    setState(() {
      _tab = NavTab.playlist;
      _selectedPlaylistId = id;
    });
  }

  SettingsCategory _settingsInitialCategory = SettingsCategory.general;

  void _openFolderSettings() {
    setState(() {
      _settingsInitialCategory = SettingsCategory.library;
      _tab = NavTab.settings;
    });
  }

  void _openModulesSettings() {
    setState(() {
      _settingsInitialCategory = SettingsCategory.modules;
      _tab = NavTab.settings;
    });
  }

  void _openSearch() {
    setState(() {
      _tab = NavTab.search;
      _searchFocusNonce++;
    });
  }

  void _openFavorites() {
    setState(() => _tab = NavTab.favorites);
  }

  void _openPodcastSearch(String query) {
    setState(() {
      _tab = NavTab.search;
      _searchExternalQuery = query;
      _searchExternalPodcastsOnly = true;
      _searchExternalNonce++;
      _searchFocusNonce++;
    });
  }

  void _openRecap() {
    setState(() => _tab = NavTab.recap);
  }

  void _openPodcasts() {
    setState(() {
      _tab = NavTab.podcasts;
      _lastLibraryTab = NavTab.podcasts;
      _tabDirection = 1;
    });
  }

  void _openPodcastShow(PlatformInt64 feedId) {
    setState(() {
      _tab = NavTab.podcasts;
      _lastLibraryTab = NavTab.podcasts;
      _externalPodcastFeedId = feedId;
      _externalPodcastNonce++;
      _tabDirection = 1;
    });
  }

  void _toggleRightPanel(RightPanelTab tab) {
    setState(() {
      if (_rightPanelOpen && _rightPanelTab == tab) {
        _rightPanelOpen = false;
      } else {
        _rightPanelOpen = true;
        _rightPanelTab = tab;
      }
    });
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
      _openPlaylist(created.id);
    }
  }

  Future<void> _importM3uPlaylist() async {
    final imported = await showPlaylistImportDialog(
      context: context,
      controller: widget.controller,
    );
    if (imported != null && mounted) {
      _openPlaylist(imported.id);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t('Imported playlist "{name}"', {'name': imported.name})),
          behavior: SnackBarBehavior.floating,
          width: 320,
        ),
      );
    }
  }

  void _handleSidebarDragStart() {
    final ctrl = widget.controller;
    setState(() {
      _draggingSidebar = true;
      _sidebarDragRawWidth = _sidebarCollapsed
          ? _collapsedWidth
          : ctrl.sidebarWidth.clamp(176.0, 380.0);
    });
  }

  void _handleSidebarDragDelta(double dx) {
    final ctrl = widget.controller;
    final nextRaw = (_sidebarDragRawWidth ?? ctrl.sidebarWidth) + dx;
    _sidebarDragRawWidth = nextRaw.clamp(40.0, 380.0);
    if (_sidebarDragRawWidth! < _collapseThreshold) {
      if (!_sidebarCollapsed) {
        setState(() => _sidebarCollapsed = true);
      }
    } else {
      if (_sidebarCollapsed) {
        setState(() => _sidebarCollapsed = false);
      }
      ctrl.previewSidebarWidth(_sidebarDragRawWidth!.clamp(176.0, 380.0));
    }
  }

  void _handleSidebarDragEnd() {
    setState(() {
      _draggingSidebar = false;
      _sidebarDragRawWidth = null;
    });
    unawaited(widget.controller.saveUiPrefs());
  }

  Widget _buildMainContent(
    NavTab activeTab,
    String routeKey,
    PlayerController ctrl,
  ) {
    _visitedTabs.add(activeTab);
    final stackIndex = switch (activeTab) {
      NavTab.home => 0,
      NavTab.songs => 1,
      NavTab.albums => 2,
      NavTab.artists => 3,
      NavTab.search => 4,
      _ => 5,
    };

    final detailOpen = switch (activeTab) {
      NavTab.albums => _albumsDetailOpen || _externalAlbumId != null,
      NavTab.artists => _artistsDetailOpen || _externalArtistName != null,
      _ => false,
    };
    final showLibraryBar = _isLibraryTab(activeTab) && !detailOpen;

    final stack = DirectionalIndexedStack(
      index: stackIndex,
      direction: _tabDirection,
      children: [
        _visitedTabs.contains(NavTab.home)
            ? HomeView(
                controller: ctrl,
                onOpenAlbum: _openAlbum,
                onOpenArtist: _openArtist,
                onOpenFavorites: _openFavorites,
                onOpenSettings: _openFolderSettings,
                onOpenSearch: _openSearch,
                onOpenRecap: _openRecap,
                onOpenPodcasts: _openPodcasts,
                onOpenPodcastShow: _openPodcastShow,
              )
            : const SizedBox.shrink(),
        _visitedTabs.contains(NavTab.songs)
            ? SongsView(
                controller: ctrl,
                onOpenArtist: _openArtist,
                onOpenAlbum: _openAlbum,
                onOpenSettings: _openFolderSettings,
              )
            : const SizedBox.shrink(),
        _visitedTabs.contains(NavTab.albums)
            ? AlbumsView(
                controller: ctrl,
                externalAlbumId: _externalAlbumId,
                externalSelectionNonce: _externalAlbumNonce,
                onOpenArtist: _openArtist,
                onOpenAlbum: _openAlbum,
                onOpenSettings: _openFolderSettings,
                onDetailChanged: (open) => setState(() {
                  _albumsDetailOpen = open;
                  if (!open) _externalAlbumId = null;
                }),
              )
            : const SizedBox.shrink(),
        _visitedTabs.contains(NavTab.artists)
            ? ArtistsView(
                controller: ctrl,
                externalArtistName: _externalArtistName,
                externalSelectionNonce: _externalArtistNonce,
                onOpenAlbum: _openAlbum,
                onOpenArtist: _openArtist,
                onDetailChanged: (open) => setState(() {
                  _artistsDetailOpen = open;
                  if (!open) _externalArtistName = null;
                }),
              )
            : const SizedBox.shrink(),
        _visitedTabs.contains(NavTab.search)
            ? SearchView(
                controller: ctrl,
                onOpenAlbum: _openAlbum,
                onOpenArtist: _openArtist,
                onOpenPlaylist: _openPlaylist,
                onOpenOnlineSettings: _openModulesSettings,
                onOpenPodcastShow: _openPodcastShow,
                focusNonce: _searchFocusNonce,
                externalQuery: _searchExternalQuery,
                externalNonce: _searchExternalNonce,
                externalPodcastsOnly: _searchExternalPodcastsOnly,
              )
            : const SizedBox.shrink(),
        stackIndex == 5
            ? DirectionalTabSwitcher<String>(
                activeKey: routeKey,
                direction: _tabDirection,
                child: _buildDynamicView(activeTab, ctrl),
              )
            : const SizedBox.shrink(),
      ],
    );

    if (!showLibraryBar) return stack;

    return Column(
      children: [
        _LibrarySubTabBar(
          activeTab: activeTab,
          controller: ctrl,
          onSelect: (nav) => setState(() {
            if (nav == NavTab.albums) {
              _externalAlbumId = null;
              _albumsDetailOpen = false;
            }
            if (nav == NavTab.artists) {
              _externalArtistName = null;
              _artistsDetailOpen = false;
            }
            if (nav == NavTab.podcasts) {
              _externalPodcastFeedId = null;
            }
            _tabDirection = nav.index >= _tab.index ? 1 : -1;
            _lastLibraryTab = nav;
            _tab = nav;
          }),
        ),
        Expanded(child: stack),
      ],
    );
  }

  Widget _buildDynamicView(NavTab activeTab, PlayerController ctrl) {
    return switch (activeTab) {
      NavTab.folders => FoldersView(
          controller: ctrl,
          onOpenArtist: _openArtist,
          onOpenAlbum: _openAlbum,
        ),
      NavTab.offlineCache => OfflineCachePlaylistView(
          controller: ctrl,
        ),
      NavTab.downloads => DownloadsView(
          controller: ctrl,
        ),
      NavTab.podcasts => PodcastsView(
          controller: ctrl,
          externalFeedId: _externalPodcastFeedId,
          externalNonce: _externalPodcastNonce,
          onSearch: _openPodcastSearch,
        ),
      NavTab.sources => SourcesView(controller: ctrl),
      NavTab.recap => RecapView(
          controller: ctrl,
          onOpenArtist: _openArtist,
          onOpenAlbum: _openAlbum,
        ),
      NavTab.settings => SettingsView(
          key: ValueKey(_settingsInitialCategory),
          controller: ctrl,
          initialCategory: _settingsInitialCategory,
        ),
      NavTab.favorites => FavoritesView(
          controller: ctrl,
          onOpenArtist: _openArtist,
          onOpenAlbum: _openAlbum,
        ),
      NavTab.playlist => _selectedPlaylistId != null
          ? PlaylistsView(
              playlistId: _selectedPlaylistId!,
              controller: ctrl,
              onPlaylistDeleted: () => setState(() {
                _selectedPlaylistId = null;
                _tabDirection = -1;
                _tab = NavTab.home;
              }),
              onOpenArtist: _openArtist,
              onOpenAlbum: _openAlbum,
            )
          : const SizedBox.shrink(),
      _ => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;

        if (ctrl.initError != null) {
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(AppIcons.error,
                        size: 44, color: AppTheme.danger),
                    const SizedBox(height: 12),
                    Text(
                      t('Failed to initialize NeoModern core'),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      ctrl.initError!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppTheme.zinc400),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        if (!ctrl.initialized) {
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 14),
                  Text(
                    t('Starting NeoModern...'),
                    style: const TextStyle(color: AppTheme.zinc400),
                  ),
                ],
              ),
            ),
          );
        }

        final activeTab =
            (_tab == NavTab.sources && !ctrl.hasEnabledSourceProviders)
                ? NavTab.home
                : _tab;

        final routeKey = activeTab == NavTab.playlist
            ? 'playlist:${_selectedPlaylistId ?? ''}'
            : activeTab.name;

        final sidebarWidth = _sidebarCollapsed
            ? _collapsedWidth
            : ctrl.sidebarWidth.clamp(176.0, 380.0);

        return LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 680) {
              return MobileShell(controller: ctrl);
            }

            return Focus(
              autofocus: true,
              onKeyEvent: _handleKeyEvent,
              child: Stack(
                children: [
                  Scaffold(
                    backgroundColor: AppTheme.zinc950,
                    bottomNavigationBar: RepaintBoundary(
                      child: PlayerBar(
                        controller: ctrl,
                        rightPanelOpen: _rightPanelOpen,
                        rightPanelTab: _rightPanelTab,
                        onTogglePanel: _toggleRightPanel,
                        onOpenArtist: _openArtist,
                        onOpenAlbum: _openAlbum,
                      ),
                    ),
                    body: Stack(
                      children: [
                        Column(
                          children: [
                            UpdateBanner(controller: ctrl),
                            Expanded(
                              child: Row(
                                children: [
                                  RepaintBoundary(
                                    child: _Sidebar(
                                    width: sidebarWidth,
                                    collapsed: _sidebarCollapsed,
                                    dragging: _draggingSidebar,
                                    selected: activeTab,
                                    lastLibraryTab: _lastLibraryTab,
                                    selectedPlaylistId: _selectedPlaylistId,
                                    externalAlbumId: _externalAlbumId,
                                    controller: ctrl,
                                    onToggleCollapse: () => setState(
                                      () => _sidebarCollapsed =
                                          !_sidebarCollapsed,
                                    ),
                                    onSelect: (nav) => setState(() {
                                      if (nav == NavTab.albums) {
                                        _externalAlbumId = null;
                                      }
                                      if (nav == NavTab.artists) {
                                        _externalArtistName = null;
                                      }
                                      if (_isLibraryTab(nav)) {
                                        _lastLibraryTab = nav;
                                      }
                                      _tabDirection =
                                          nav.index >= _tab.index ? 1 : -1;
                                      _tab = nav;
                                    }),
                                    onSelectPlaylist: _openPlaylist,
                                    onOpenAlbum: _openAlbum,
                                    onCreatePlaylist: _createPlaylist,
                                    onImportM3u: _importM3uPlaylist,
                                    onOpenProfiles: () =>
                                        showProfilesDialog(context, ctrl),
                                  ),
                                  ),
                                  _ResizeHandle(
                                    tooltip: t('Resize sidebar'),
                                    onDragStart: _handleSidebarDragStart,
                                    onDragDelta: _handleSidebarDragDelta,
                                    onDragEnd: _handleSidebarDragEnd,
                                  ),
                                  Expanded(
                                    child: RepaintBoundary(
                                      child: _buildMainContent(
                                        activeTab,
                                        routeKey,
                                        ctrl,
                                      ),
                                    ),
                                  ),
                                  if (_rightPanelOpen) ...[
                                    _ResizeHandle(
                                      tooltip: t('Resize right panel'),
                                      onDragDelta: (dx) =>
                                          ctrl.previewRightPanelWidth(
                                        ctrl.rightPanelWidth - dx,
                                      ),
                                      onDragEnd: () =>
                                          unawaited(ctrl.saveUiPrefs()),
                                    ),
                                    RepaintBoundary(
                                      child: RightPanel(
                                        width: ctrl.rightPanelWidth
                                            .clamp(270.0, 480.0),
                                        controller: ctrl,
                                        activeTab: _rightPanelTab,
                                        onTabChanged: (t) =>
                                            setState(() => _rightPanelTab = t),
                                        onClose: () => setState(
                                            () => _rightPanelOpen = false),
                                        onOpenArtist: _openArtist,
                                        onOpenAlbum: _openAlbum,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        ErrorToastOverlay(
                          message: ctrl.lastError,
                          onDismiss: ctrl.clearError,
                          bottomOffset: 16,
                        ),
                      ],
                    ),
                  ),
                  if (ctrl.isProfileLocked)
                    ProfileLockOverlay(controller: ctrl),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle({
    required this.tooltip,
    required this.onDragDelta,
    required this.onDragEnd,
    this.onDragStart,
  });

  final String tooltip;
  final VoidCallback? onDragStart;
  final ValueChanged<double> onDragDelta;
  final VoidCallback onDragEnd;

  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: (_) {
          setState(() => _dragging = true);
          widget.onDragStart?.call();
        },
        onHorizontalDragUpdate: (details) =>
            widget.onDragDelta(details.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onDragEnd();
        },
        onHorizontalDragCancel: () {
          setState(() => _dragging = false);
          widget.onDragEnd();
        },
        child: Tooltip(
          message: widget.tooltip,
          waitDuration: const Duration(milliseconds: 600),
          child: SizedBox(
            width: 5,
            height: double.infinity,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: active ? 2 : 1,
                color: active
                    ? AppTheme.accent500
                    : AppTheme.zinc800.withValues(alpha: 0.80),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.width,
    required this.collapsed,
    required this.dragging,
    required this.selected,
    required this.lastLibraryTab,
    required this.selectedPlaylistId,
    required this.externalAlbumId,
    required this.controller,
    required this.onToggleCollapse,
    required this.onSelect,
    required this.onSelectPlaylist,
    required this.onOpenAlbum,
    required this.onCreatePlaylist,
    required this.onImportM3u,
    required this.onOpenProfiles,
  });

  final double width;
  final bool collapsed;
  final bool dragging;
  final NavTab selected;
  final NavTab lastLibraryTab;
  final PlatformInt64? selectedPlaylistId;
  final PlatformInt64? externalAlbumId;
  final PlayerController controller;
  final VoidCallback onToggleCollapse;
  final ValueChanged<NavTab> onSelect;
  final ValueChanged<PlatformInt64> onSelectPlaylist;
  final ValueChanged<PlatformInt64> onOpenAlbum;
  final VoidCallback onCreatePlaylist;
  final VoidCallback onImportM3u;
  final VoidCallback onOpenProfiles;

  bool get _isOnLibraryTab =>
      _AppShellState._isLibraryTab(selected) &&
      !(selected == NavTab.albums && externalAlbumId != null);

  @override
  Widget build(BuildContext context) {
    final playlists = controller.playlists;
    final pinned = controller.pinnedItems;
    final unpinnedPlaylists = playlists
        .where((p) => !controller.isPinned('playlist', p.id))
        .toList();
    final activeContext = controller.snapshot.context;

    final Widget? libraryBadge = controller.failedDownloadCount > 0
        ? Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: AppTheme.danger.withAlpha(36),
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              border: Border.all(color: AppTheme.danger.withAlpha(110)),
            ),
            child: Text(
              '${controller.failedDownloadCount}',
              style: AppTheme.monoStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppTheme.danger,
              ),
            ),
          )
        : controller.activeDownloadCount > 0
            ? Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 5,
                  vertical: 1.5,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.accentMuted,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                ),
                child: Text(
                  '${controller.activeDownloadCount}',
                  style: AppTheme.monoStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.accent400,
                  ),
                ),
              )
            : null;

    return AnimatedContainer(
      duration: dragging ? Duration.zero : const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      width: width,
      padding: EdgeInsets.fromLTRB(
        collapsed ? 8 : 12,
        14,
        collapsed ? 8 : 12,
        10,
      ),
      color: AppTheme.zinc900.withValues(alpha: 0.50),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top Header
          if (collapsed)
            Column(
              children: [
                const _LogoBadge(),
                const SizedBox(height: 10),
                _CollapseButton(
                  collapsed: true,
                  onPressed: onToggleCollapse,
                ),
              ],
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  const _LogoBadge(),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Neomodern',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.displayStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w500,
                        color: AppTheme.editorialPaper,
                        letterSpacing: 0.1,
                      ),
                    ),
                  ),
                  _CollapseButton(
                    collapsed: false,
                    onPressed: onToggleCollapse,
                  ),
                ],
              ),
            ),

          const SizedBox(height: 12),

          // Primary Nav (4 top-level destinations; Library sub-tabs live at top of main pane)
          _NavItem(
            icon: AppIcons.home,
            label: t('Home'),
            collapsed: collapsed,
            active: selected == NavTab.home,
            onTap: () => onSelect(NavTab.home),
          ),
          const SizedBox(height: 2),
          _NavItem(
            icon: AppIcons.search,
            label: t('Search'),
            collapsed: collapsed,
            active: selected == NavTab.search,
            trailingWidget: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
              decoration: BoxDecoration(
                color: AppTheme.zinc800.withValues(alpha: 0.60),
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: AppTheme.hairline),
              ),
              child: Text(
                'Ctrl K',
                style: AppTheme.monoStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  color: AppTheme.zinc400,
                ),
              ),
            ),
            onTap: () => onSelect(NavTab.search),
          ),
          const SizedBox(height: 2),
          _NavItem(
            icon: AppIcons.library,
            label: t('Library'),
            collapsed: collapsed,
            active: _isOnLibraryTab,
            trailingWidget: libraryBadge,
            trailing: libraryBadge == null && controller.trackCount > 0
                ? '${controller.trackCount}'
                : null,
            onTap: () => onSelect(lastLibraryTab),
          ),
          const SizedBox(height: 2),
          _NavItem(
            icon: AppIcons.recap,
            label: t('Recap'),
            collapsed: collapsed,
            active: selected == NavTab.recap,
            onTap: () => onSelect(NavTab.recap),
          ),

          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            child: Divider(height: 1, color: AppTheme.hairline),
          ),

          // YOUR LIBRARY header
          if (!collapsed)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 2, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      t('YOUR LIBRARY'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.kickerStyle(
                        fontSize: 10.5,
                        color: AppTheme.zinc500,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: t('Create'),
                    padding: EdgeInsets.zero,
                    color: AppTheme.zinc900,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                      side: const BorderSide(color: AppTheme.zinc700),
                    ),
                    onSelected: (val) {
                      if (val == 'new') {
                        onCreatePlaylist();
                      } else if (val == 'import') {
                        onImportM3u();
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem<String>(
                        value: 'new',
                        child: Row(
                          children: [
                            const Icon(
                              AppIcons.queue,
                              size: 16,
                              color: AppTheme.zinc400,
                            ),
                            const SizedBox(width: 10),
                            Text(t('Create Playlist')),
                          ],
                        ),
                      ),
                      PopupMenuItem<String>(
                        value: 'import',
                        child: Row(
                          children: [
                            const Icon(
                              AppIcons.file,
                              size: 16,
                              color: AppTheme.zinc400,
                            ),
                            const SizedBox(width: 10),
                            Text(t('Import M3U Playlist')),
                          ],
                        ),
                      ),
                    ],
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(
                        AppIcons.plus,
                        size: 18,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // Spotify-style library list
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 8),
              children: [
                _SidebarLibraryRow(
                  title: t('Favorites'),
                  subtitle: controller.favoriteCount > 0
                      ? '${t('Playlist')} · ${controller.favoriteCount}'
                      : t('Playlist'),
                  collapsed: collapsed,
                  active: selected == NavTab.favorites,
                  isPlayingContext: activeContext == 'favorites',
                  isGlobalPlaying: controller.isPlaying,
                  onTap: () => onSelect(NavTab.favorites),
                  onPlayToggle: () {
                    if (activeContext == 'favorites') {
                      controller.togglePause();
                    } else if (controller.favoriteCount > 0) {
                      controller.playFavorites(0);
                    } else {
                      onSelect(NavTab.favorites);
                    }
                  },
                  cover: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      gradient: AppTheme.favoritesGradient,
                      border: Border.all(color: AppTheme.hairline),
                    ),
                    alignment: Alignment.center,
                    child: const Icon(
                      AppIcons.star,
                      size: 16,
                      color: AppTheme.signalRec,
                    ),
                  ),
                ),
                for (final item in pinned)
                  _buildPinnedRow(
                    item: item,
                    playlists: playlists,
                    activeContext: activeContext,
                  ),
                for (final pl in unpinnedPlaylists)
                  _SidebarLibraryRow(
                    title: pl.name,
                    subtitle: pl.trackCount > 0
                        ? '${t('Playlist')} · ${pl.trackCount}'
                        : t('Playlist'),
                    collapsed: collapsed,
                    active: selected == NavTab.playlist &&
                        selectedPlaylistId == pl.id,
                    isPlayingContext: activeContext == 'playlist:${pl.id}',
                    isGlobalPlaying: controller.isPlaying,
                    onTap: () => onSelectPlaylist(pl.id),
                    onPlayToggle: () {
                      if (activeContext == 'playlist:${pl.id}') {
                        controller.togglePause();
                      } else {
                        controller.playPlaylist(pl.id, 0);
                      }
                    },
                    cover: PlaylistCoverWidget(
                      playlist: pl,
                      size: 36,
                      borderRadius: AppTheme.radiusXs,
                    ),
                  ),
              ],
            ),
          ),

          // Footer: scan status + compact single-row Profile / Shortcuts / Settings
          if (controller.isScanning)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                mainAxisAlignment: collapsed
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  const SizedBox(
                    width: 8,
                    height: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppTheme.accent500,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                  if (!collapsed) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        t('Scanning ({n})', {'n': controller.scannedCount}),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.accent400,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Divider(height: 1, color: AppTheme.hairline),
          ),

          if (!collapsed)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _SidebarProfileAvatarButton(
                  controller: controller,
                  onTap: onOpenProfiles,
                ),
                const Spacer(),
                _FooterIconButton(
                  icon: AppIcons.terminal,
                  tooltip: '${t('Keyboard Shortcuts')} (?)',
                  active: false,
                  onTap: () => unawaited(showShortcutsDialog(context)),
                ),
                const SizedBox(width: 6),
                _FooterIconButton(
                  icon: AppIcons.settings,
                  tooltip: t('Settings'),
                  active: selected == NavTab.settings,
                  onTap: () => onSelect(NavTab.settings),
                ),
              ],
            )
          else
            Column(
              children: [
                _SidebarProfileAvatarButton(
                  controller: controller,
                  onTap: onOpenProfiles,
                ),
                const SizedBox(height: 6),
                _FooterIconButton(
                  icon: AppIcons.terminal,
                  tooltip: '${t('Keyboard Shortcuts')} (?)',
                  active: false,
                  onTap: () => unawaited(showShortcutsDialog(context)),
                ),
                const SizedBox(height: 6),
                _FooterIconButton(
                  icon: AppIcons.settings,
                  tooltip: t('Settings'),
                  active: selected == NavTab.settings,
                  onTap: () => onSelect(NavTab.settings),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildPinnedRow({
    required UiPinnedItem item,
    required List<UiPlaylistInfo> playlists,
    required String? activeContext,
  }) {
    final isAlbum = item.kind == 'album';
    final contextKey = '${item.kind}:${item.targetId}';
    final matchingPlaylist = isAlbum
        ? null
        : playlists.cast<UiPlaylistInfo?>().firstWhere(
              (p) => p?.id == item.targetId,
              orElse: () => null,
            );

    final Widget coverWidget = matchingPlaylist != null
        ? PlaylistCoverWidget(
            playlist: matchingPlaylist,
            size: 36,
            borderRadius: AppTheme.radiusXs,
          )
        : CoverArt(
            path: item.coverPath,
            size: 36,
            borderRadius: AppTheme.radiusXs,
            iconSize: 16,
            fallbackIcon:
                isAlbum ? AppIcons.albums : AppIcons.queue,
          );

    final active = isAlbum
        ? (selected == NavTab.albums && externalAlbumId == item.targetId)
        : (selected == NavTab.playlist && selectedPlaylistId == item.targetId);

    final subtitle = isAlbum
        ? (item.subtitle.isNotEmpty
            ? '${t('Album')} · ${item.subtitle}'
            : t('Album'))
        : t('Playlist');

    return _SidebarLibraryRow(
      title: item.title,
      subtitle: subtitle,
      collapsed: collapsed,
      active: active,
      isPinned: true,
      isPlayingContext: activeContext == contextKey,
      isGlobalPlaying: controller.isPlaying,
      onTap: () {
        if (isAlbum) {
          onOpenAlbum(item.targetId);
        } else {
          onSelectPlaylist(item.targetId);
        }
      },
      onPlayToggle: () {
        if (activeContext == contextKey) {
          controller.togglePause();
        } else if (isAlbum) {
          controller.playAlbum(item.targetId, 0);
        } else {
          controller.playPlaylist(item.targetId, 0);
        }
      },
      cover: coverWidget,
    );
  }
}

class _LogoBadge extends StatelessWidget {
  const _LogoBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppTheme.accent400, AppTheme.accent700],
        ),
      ),
      alignment: Alignment.center,
      child: const NeoModernLogo(
        size: 16,
        color: Colors.white,
      ),
    );
  }
}

class _CollapseButton extends StatefulWidget {
  const _CollapseButton({
    required this.collapsed,
    required this.onPressed,
  });

  final bool collapsed;
  final VoidCallback onPressed;

  @override
  State<_CollapseButton> createState() => _CollapseButtonState();
}

class _CollapseButtonState extends State<_CollapseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.collapsed ? t('Expand sidebar') : t('Collapse sidebar'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onPressed,
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: _hovered ? AppTheme.zinc800 : Colors.transparent,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            ),
            child: Icon(
              widget.collapsed
                  ? Icons.chevron_right_rounded
                  : AppIcons.sidebarClose,
              size: 16,
              color: _hovered ? AppTheme.zinc100 : AppTheme.zinc400,
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.collapsed,
    required this.active,
    required this.onTap,
    this.trailing,
    this.trailingWidget,
  });

  final IconData icon;
  final String label;
  final bool collapsed;
  final bool active;
  final VoidCallback onTap;
  final String? trailing;
  final Widget? trailingWidget;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.active
        ? Colors.white.withValues(alpha: 0.04)
        : (_hovered
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.transparent);
    final fg = widget.active ? AppTheme.editorialPaper : AppTheme.zinc400;

    Widget tile = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: EdgeInsets.fromLTRB(
            widget.collapsed ? 8 : (widget.active ? 10 : 8),
            6,
            8,
            6,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: widget.active && !widget.collapsed
                ? BorderRadius.zero
                : BorderRadius.circular(AppTheme.radiusXs),
            border: widget.active && !widget.collapsed
                ? const Border(
                    left: BorderSide(
                      color: AppTheme.editorialPaper,
                      width: 2,
                    ),
                  )
                : null,
          ),
          child: Row(
            mainAxisAlignment: widget.collapsed
                ? MainAxisAlignment.center
                : MainAxisAlignment.start,
            children: [
              Icon(
                widget.icon,
                size: 18,
                color: fg.withValues(alpha: 0.92),
              ),
              if (!widget.collapsed) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight:
                          widget.active ? FontWeight.w600 : FontWeight.w400,
                      color: fg,
                    ),
                  ),
                ),
                if (widget.trailingWidget != null)
                  widget.trailingWidget!
                else if (widget.trailing != null)
                  Text(
                    widget.trailing!,
                    style: AppTheme.monoStyle(
                      fontSize: 11,
                      color: AppTheme.zinc500,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );

    if (widget.collapsed) {
      tile = Tooltip(message: widget.label, child: tile);
    }

    return tile;
  }
}

class _SidebarLibraryRow extends StatefulWidget {
  const _SidebarLibraryRow({
    required this.title,
    required this.subtitle,
    required this.collapsed,
    required this.active,
    required this.cover,
    required this.onTap,
    required this.onPlayToggle,
    this.isPinned = false,
    this.isPlayingContext = false,
    this.isGlobalPlaying = false,
  });

  final String title;
  final String subtitle;
  final bool collapsed;
  final bool active;
  final Widget cover;
  final VoidCallback onTap;
  final VoidCallback onPlayToggle;
  final bool isPinned;
  final bool isPlayingContext;
  final bool isGlobalPlaying;

  @override
  State<_SidebarLibraryRow> createState() => _SidebarLibraryRowState();
}

class _SidebarLibraryRowState extends State<_SidebarLibraryRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.active
        ? AppTheme.zinc800
        : (_hovered
            ? AppTheme.zinc800.withValues(alpha: 0.60)
            : Colors.transparent);

    final showPause = widget.isPlayingContext && widget.isGlobalPlaying;

    Widget coverWithOverlay = SizedBox(
      width: 36,
      height: 36,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.cover,
          IgnorePointer(
            ignoring: !_hovered,
            child: AnimatedOpacity(
              opacity: _hovered ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 150),
              child: GestureDetector(
                onTap: widget.onPlayToggle,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    showPause ? AppIcons.pause : AppIcons.play,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    Widget row = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          ),
          child: widget.collapsed
              ? Center(child: coverWithOverlay)
              : Row(
                  children: [
                    coverWithOverlay,
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              height: 1.25,
                              fontWeight: widget.isPlayingContext
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: widget.isPlayingContext
                                  ? AppTheme.signalRec
                                  : AppTheme.zinc50,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Row(
                            children: [
                              if (widget.isPinned) ...[
                                const Icon(
                                  AppIcons.pin,
                                  size: 12,
                                  color: AppTheme.zinc400,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Expanded(
                                child: Text(
                                  widget.subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    height: 1.25,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (widget.isPlayingContext) ...[
                      const SizedBox(width: 6),
                      const Icon(
                        AppIcons.volumeHigh,
                        size: 14,
                        color: AppTheme.signalRec,
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );

    if (widget.collapsed) {
      row = Tooltip(message: widget.title, child: row);
    }

    return row;
  }
}

class _SidebarProfileAvatarButton extends StatefulWidget {
  const _SidebarProfileAvatarButton({
    required this.controller,
    required this.onTap,
  });

  final PlayerController controller;
  final VoidCallback onTap;

  @override
  State<_SidebarProfileAvatarButton> createState() =>
      _SidebarProfileAvatarButtonState();
}

class _SidebarProfileAvatarButtonState
    extends State<_SidebarProfileAvatarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final profile = widget.controller.activeProfile;
    final name = profile?.name ?? t('Profile');
    final color = profile != null
        ? parseProfileColor(profile.color)
        : AppTheme.accent500;

    return Tooltip(
      message: name,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: _hovered ? AppTheme.editorialPaper : AppTheme.hairline,
                width: _hovered ? 1.5 : 1.0,
              ),
            ),
            alignment: Alignment.center,
            child: ClipOval(
              child: ProfileAvatar(
                profileId: profile?.id.toInt() ?? 0,
                name: name,
                color: color,
                size: 28,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FooterIconButton extends StatefulWidget {
  const _FooterIconButton({
    required this.icon,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_FooterIconButton> createState() => _FooterIconButtonState();
}

class _FooterIconButtonState extends State<_FooterIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final bg = widget.active
        ? AppTheme.zinc800
        : (_hovered ? AppTheme.zinc800.withValues(alpha: 0.7) : Colors.transparent);
    final fg = widget.active || _hovered ? AppTheme.zinc50 : AppTheme.zinc400;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(AppTheme.radiusXs),
              border: Border.all(
                color: widget.active ? AppTheme.hairlineStrong : AppTheme.hairline,
              ),
            ),
            alignment: Alignment.center,
            child: Icon(widget.icon, size: 15, color: fg),
          ),
        ),
      ),
    );
  }
}

/// Top sub-navigation bar shown inside desktop Library views so the left sidebar
/// stays focused on 4 primary destinations + YOUR LIBRARY playlists.
class _LibrarySubTabBar extends StatelessWidget {
  const _LibrarySubTabBar({
    required this.activeTab,
    required this.controller,
    required this.onSelect,
  });

  final NavTab activeTab;
  final PlayerController controller;
  final ValueChanged<NavTab> onSelect;

  @override
  Widget build(BuildContext context) {
    final items = <(NavTab, IconData, String, String?, Color?)>[
      (
        NavTab.songs,
        AppIcons.songs,
        t('Songs'),
        controller.trackCount > 0 ? '${controller.trackCount}' : null,
        null,
      ),
      (
        NavTab.albums,
        AppIcons.albums,
        t('Albums'),
        controller.albumCount > 0 ? '${controller.albumCount}' : null,
        null,
      ),
      (NavTab.artists, AppIcons.artists, t('Artists'), null, null),
      (
        NavTab.podcasts,
        AppIcons.podcasts,
        t('Podcasts'),
        controller.podcastShows.isNotEmpty
            ? '${controller.podcastShows.length}'
            : null,
        null,
      ),
      (NavTab.folders, AppIcons.folder, t('Folders'), null, null),
      (NavTab.offlineCache, AppIcons.cloud, t('Offline'), null, null),
      if (controller.downloads.isNotEmpty || activeTab == NavTab.downloads)
        (
          NavTab.downloads,
          AppIcons.download,
          t('Downloads'),
          controller.failedDownloadCount > 0
              ? '${controller.failedDownloadCount}'
              : (controller.activeDownloadCount > 0
                    ? '${controller.activeDownloadCount}'
                    : null),
          controller.failedDownloadCount > 0 ? AppTheme.danger : null,
        ),
      if (controller.hasEnabledSourceProviders || activeTab == NavTab.sources)
        (NavTab.sources, AppIcons.sources, t('Sources'), null, null),
    ];

    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: const BoxDecoration(
        color: AppTheme.zinc950,
        border: Border(bottom: BorderSide(color: AppTheme.hairline)),
      ),
      child: DesktopHorizontalScroll(
        wheelScrollsHorizontally: true,
        showArrows: false,
        showScrollbar: false,
        builder: (context, tabCtrl) => ListView.separated(
          controller: tabCtrl,
          scrollDirection: Axis.horizontal,
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 4),
          itemBuilder: (_, i) {
            final (tab, icon, label, badge, badgeColor) = items[i];
            final active = activeTab == tab;
            return _LibrarySubTabChip(
              icon: icon,
              label: label,
              badge: badge,
              badgeColor: badgeColor,
              active: active,
              onTap: () => onSelect(tab),
            );
          },
        ),
      ),
    );
  }
}

class _LibrarySubTabChip extends StatefulWidget {
  const _LibrarySubTabChip({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
    this.badge,
    this.badgeColor,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  final String? badge;
  final Color? badgeColor;

  @override
  State<_LibrarySubTabChip> createState() => _LibrarySubTabChipState();
}

class _LibrarySubTabChipState extends State<_LibrarySubTabChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final fg = widget.active
        ? AppTheme.zinc50
        : (_hovered ? AppTheme.zinc200 : AppTheme.zinc400);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: widget.active ? AppTheme.accent500 : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 14, color: fg),
              const SizedBox(width: 6),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: widget.active ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
              if (widget.badge != null) ...[
                const SizedBox(width: 6),
                Text(
                  widget.badge!,
                  style: AppTheme.monoStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: widget.badgeColor ?? AppTheme.zinc500,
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
