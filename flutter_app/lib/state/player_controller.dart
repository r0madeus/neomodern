import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';
import 'package:neomodern/platform/desktop_tray_bridge.dart';
import 'package:neomodern/platform/update_installer.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/src/rust/api/neomodern.dart' as rust_api;
import 'package:neomodern/state/search_history_store.dart';
import 'package:neomodern/state/system_tools.dart';
import 'package:neomodern/ui/mobile/cover_tint.dart';
import 'package:path_provider/path_provider.dart';

class PlayerController extends ChangeNotifier {
  static const int _pageSize = 100;
  static const int _albumPageSize = 60;
  static const int _artistPageSize = 60;

  bool _initialized = false;
  String? _initError;
  String? _lastError;

  UiPlayerSnapshot _snapshot = UiPlayerSnapshot(
    status: 'stopped',
    currentIndex: null,
    current: null,
    queueLength: 0,
    queueVersion: BigInt.zero,
    positionSeconds: 0,
    durationSeconds: null,
    volume: 100,
    shuffle: false,
    repeat: 'off',
    replaygain: 'album',
    gapless: true,
    wasapiExclusive: false,
    eqEnabled: false,
    eqPreampDb: 0,
    eqGainsDb: Float64List(10),
    crossfadeSeconds: 0,
    playbackSpeed: 1.0,
    audioDevice: 'auto',
    sleepEndsAt: null,
    sleepEndOfTrack: false,
    previousTrack: null,
    nextTrack: null,
    context: null,
  );

  final ValueNotifier<double> positionNotifier = ValueNotifier<double>(0);

  String? _currentCoverPath;
  String? _coverLookupPath;

  StreamSubscription<UiEvent>? _eventSub;
  Timer? _interpTimer;
  double _anchorPosition = 0;
  DateTime _anchorTime = DateTime.now();
  bool _seeking = false;
  double _lastNonZeroVolume = 100;

  // Library state
  bool _isScanning = false;
  int _scannedCount = 0;
  List<UiFolderInfo> _folders = const [];
  List<UiFolderInfo> _missingFolders = const [];
  bool _offlineMode = false;

  // Songs cache
  String _trackSearch = '';
  int _trackCount = 0;
  final Map<int, UiTrackRow> _trackCache = {};
  final Set<int> _trackPagesLoading = {};
  int _trackQueryEpoch = 0;

  // Albums cache
  String _albumSearch = '';
  int _albumCount = 0;
  final Map<int, UiAlbumRow> _albumCache = {};
  final Set<int> _albumPagesLoading = {};
  int _albumQueryEpoch = 0;

  // Artists cache
  String _artistSearch = '';
  int _artistCount = 0;
  final Map<int, UiArtistRow> _artistCache = {};
  final Set<int> _artistPagesLoading = {};
  int _artistQueryEpoch = 0;

  // Queue cache
  BigInt _cachedQueueVersion = BigInt.from(-1);
  final Map<int, UiTrackInfo> _queueCache = {};
  final Set<int> _queuePagesLoading = {};

  // Home, Favorites, Playlists
  UiHomeFeed? _homeFeed;
  List<UiPodcastFeed> _podcastShows = const [];
  List<UiPodcastEpisode> _podcastContinue = const [];
  List<UiPodcastEpisode> _podcastLatest = const [];
  final Set<int> _favoriteIds = {};
  final Set<String> _favoritePaths = {};
  List<UiTrackRow> _favoriteTracks = const [];
  List<UiPlaylistInfo> _playlists = const [];

  // Lyrics for current track
  UiLyrics? _currentLyrics;
  String? _lyricsTrackPath;
  bool _lyricsLoading = false;
  int _lyricsOffsetMs = 0;
  UiLyricsCoverage? _lyricsCoverage;
  UiLyricsShareStatus? _lyricsShareStatus;

  // Online, Downloads, Artist Enrichment, Network Settings, and Updates
  UiOnlineStatus? _onlineStatus;
  List<UiDownloadJob> _downloads = const [];
  Timer? _scanNotifyTimer;
  List<UiTagReviewItem> _tagReviews = const [];
  Timer? _downloadsThrottleTimer;
  bool _downloadsRefreshPending = false;
  UiNetSettings? _netSettings;
  UiArtistScanProgress? _artistScanProgress;
  final ValueNotifier<UiMetadataEnrichStatus?> metadataEnrichNotifier =
      ValueNotifier<UiMetadataEnrichStatus?>(null);
  UiUpdateInfo? _updateInfo;
  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  int _updateDownloadReceived = 0;
  int? _updateDownloadTotal;
  String? _downloadedUpdatePath;
  String? _updateError;
  String? _updateNotice;
  bool _updateBannerDismissed = false;
  DetectedSystemTools _detectedSystemTools = const DetectedSystemTools();
  bool _systemToolsChecked = false;
  bool _systemToolsDismissed = false;
  bool _systemToolsAttached = false;

  // Profiles, Sync, Party Queue, External Sources, and Backups
  UiProfilesState? _profilesState;
  UiSyncStatus? _syncStatus;
  UiPairingOpen? _pairingOpen;
  UiPartyStatus? _partyStatus;
  UiRemoteState? _remoteState;
  UiPartyGuestStatus? _partyGuestStatus;
  UiPartyGuestState? _partyGuestState;
  List<UiSourceProvider> _sourceProviders = const [];
  UiAutoBackupStatus? _autoBackupStatus;

  // Wave 1 preferences, cover colors, and pinned items
  UiPrefs _uiPrefs = const UiPrefs(
    language: 'system',
    welcomeDismissed: false,
    sidebarWidth: 224.0,
    rightPanelWidth: 340.0,
    scanOnStartup: true,
    showFormatBadges: true,
  );
  final Map<String, Color?> _coverColorCache = {};
  final Set<String> _coverColorLoading = {};
  int _artworkRevision = 0;

  /// Monotonically incremented whenever covers, artist portraits, or library
  /// metadata change so views like Recap reload fresh artwork immediately.
  int get artworkRevision => _artworkRevision;

  void _evictArtworkCaches() {
    _artworkRevision++;
    _coverColorCache.clear();
    _coverColorLoading.clear();
    _trackCoverCache.clear();
    _trackCoverLoading.clear();
    MobileCoverCache.clear();
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {
      // PaintingBinding may be uninitialized in headless unit tests.
    }
  }
  final Map<String, String?> _trackCoverCache = {};
  final Set<String> _trackCoverLoading = {};
  UiTrackRow? _currentTrackRow;
  String? _currentTrackRowPath;
  int? _currentPodcastEpisodeId;
  List<UiPinnedItem> _pinnedItems = const [];

  bool get initialized => _initialized;
  String? get initError => _initError;
  String? get lastError => _lastError;
  UiPlayerSnapshot get snapshot => _snapshot;
  String? get currentCoverPath => _currentCoverPath;
  Color? get currentCoverColor => coverColorCached(_currentCoverPath);
  UiTrackRow? get currentTrackRow =>
      _currentTrackRowPath == _snapshot.current?.path ? _currentTrackRow : null;
  int? get currentPodcastEpisodeId => _currentPodcastEpisodeId;
  bool get currentIsPodcast => _currentPodcastEpisodeId != null;
  UiPrefs get uiPrefs => _uiPrefs;
  String get language => _uiPrefs.language;
  bool get welcomeDismissed => _uiPrefs.welcomeDismissed;
  double get sidebarWidth => _uiPrefs.sidebarWidth;
  double get rightPanelWidth => _uiPrefs.rightPanelWidth;
  bool _closeToTray = true;
  bool get closeToTray => _closeToTray;

  bool _autoProcessDownloads = true;
  bool _autoOrganizeDownloads = false;
  bool get autoProcessDownloads => _autoProcessDownloads;
  bool get autoOrganizeDownloads => _autoOrganizeDownloads;
  String _acoustidApiKey = '';
  String get acoustidApiKey => _acoustidApiKey;
  String _podcastIndexKey = '';
  bool _podcastIndexHasSecret = false;
  String get podcastIndexKey => _podcastIndexKey;
  bool get podcastIndexHasSecret => _podcastIndexHasSecret;

  /// Monotonically incremented whenever tracks, albums, artists, folders,
  /// covers, tags, or playlists change so open detail pages refresh immediately.
  int _libraryRevision = 0;
  int get libraryRevision => _libraryRevision;
  bool get scanOnStartup => _uiPrefs.scanOnStartup;
  bool get showFormatBadges => _uiPrefs.showFormatBadges;
  List<UiPinnedItem> get pinnedItems => _pinnedItems;
  bool get isPlaying => _snapshot.status == 'playing';
  bool get isScanning => _isScanning;
  int get scannedCount => _scannedCount;
  List<UiFolderInfo> get folders => _folders;
  List<UiFolderInfo> get missingFolders => _missingFolders;
  bool get offlineMode => _offlineMode;
  String get trackSearch => _trackSearch;
  int get trackCount => _trackCount;
  String get albumSearch => _albumSearch;
  int get albumCount => _albumCount;
  String get artistSearch => _artistSearch;
  int get artistCount => _artistCount;

  UiHomeFeed? get homeFeed => _homeFeed;
  List<UiPodcastFeed> get podcastShows => _podcastShows;
  List<UiPodcastEpisode> get podcastContinue => _podcastContinue;
  List<UiPodcastEpisode> get podcastLatest => _podcastLatest;
  List<UiTrackRow> get favoriteTracks => _favoriteTracks;
  int get favoriteCount => _favoriteIds.length;
  List<UiPlaylistInfo> get playlists => _playlists;
  UiLyrics? get currentLyrics => _currentLyrics;
  bool get lyricsLoading => _lyricsLoading;
  /// Temporary per-track lyrics timing shift in milliseconds.
  /// Positive values advance lyrics earlier; negative values delay them.
  /// Automatically resets to 0 when playback switches to another track.
  int get lyricsOffsetMs => _lyricsOffsetMs;
  double get lyricsOffsetSeconds => _lyricsOffsetMs / 1000.0;

  /// Adjusts the temporary lyrics timing offset for the current track.
  void adjustLyricsOffsetMs(int deltaMs) {
    final next = (_lyricsOffsetMs + deltaMs).clamp(-30000, 30000);
    if (next == _lyricsOffsetMs) return;
    _lyricsOffsetMs = next;
    notifyListeners();
  }

  /// Resets the temporary lyrics timing offset back to 0.
  void resetLyricsOffset() {
    if (_lyricsOffsetMs == 0) return;
    _lyricsOffsetMs = 0;
    notifyListeners();
  }

  /// Compact human-readable offset label such as `0.0s`, `+0.5s`, `-0.25s`.
  static String formatLyricsOffset(int offsetMs) {
    if (offsetMs == 0) return '0.0s';
    final sign = offsetMs > 0 ? '+' : '-';
    final absSec = offsetMs.abs() / 1000.0;
    final decimals = (offsetMs.abs() % 500 == 0) ? 1 : 2;
    return '$sign${absSec.toStringAsFixed(decimals)}s';
  }

  UiLyricsCoverage? get lyricsCoverage => _lyricsCoverage;
  UiLyricsShareStatus? get lyricsShareStatus => _lyricsShareStatus;

  UiOnlineStatus? get onlineStatus => _onlineStatus;
  List<UiDownloadJob> get downloads => _downloads;

  /// Downloaded tracks whose best metadata match is waiting for a one-click
  /// review (medium confidence, 55–84).
  List<UiTagReviewItem> get tagReviews => _tagReviews;
  int get activeDownloadCount => _downloads
      .where((j) => j.state == 'queued' || j.state == 'downloading')
      .length;
  int get failedDownloadCount =>
      _downloads.where((j) => j.state == 'failed').length;
  UiNetSettings? get netSettings => _netSettings;
  UiArtistScanProgress? get artistScanProgress => _artistScanProgress;
  UiMetadataEnrichStatus? get metadataEnrichProgress =>
      metadataEnrichNotifier.value;
  UiUpdateInfo? get updateInfo => _updateInfo;
  bool get checkingUpdate => _checkingUpdate;
  bool get downloadingUpdate => _downloadingUpdate;
  int get updateDownloadReceived => _updateDownloadReceived;
  int? get updateDownloadTotal => _updateDownloadTotal;
  double? get updateDownloadFraction {
    final total = _updateDownloadTotal;
    if (total == null || total <= 0) return null;
    return (_updateDownloadReceived / total).clamp(0.0, 1.0);
  }
  String? get downloadedUpdatePath => _downloadedUpdatePath;
  String? get updateError => _updateError;
  String? get updateNotice => _updateNotice;
  bool get showUpdateBanner =>
      !_updateBannerDismissed && (_updateInfo?.updateAvailable ?? false);
  DetectedSystemTools get detectedSystemTools => _detectedSystemTools;
  bool get systemToolsChecked => _systemToolsChecked;
  bool get systemToolsPromptDismissed => _systemToolsDismissed;
  bool get systemToolsAttached => _systemToolsAttached;
  bool get hasUnconfiguredDetectedSystemTools {
    if (Platform.isAndroid ||
        _systemToolsDismissed ||
        _systemToolsAttached) {
      return false;
    }
    final ytdlpConfigured = _onlineStatus?.ytdlpPath?.isNotEmpty == true;
    if (ytdlpConfigured) return false;
    return _detectedSystemTools.hasAny;
  }

  UiProfilesState? get profilesState => _profilesState;
  bool get isProfileLocked => _profilesState?.locked ?? false;
  UiProfile? get activeProfile {
    final state = _profilesState;
    if (state == null || state.profiles.isEmpty) return null;
    for (final p in state.profiles) {
      if (p.id == state.active) return p;
    }
    return state.profiles.first;
  }

  UiSyncStatus? get syncStatus => _syncStatus;
  UiPairingOpen? get pairingOpen => _pairingOpen;
  UiPartyStatus? get partyStatus => _partyStatus;
  UiRemoteState? get remoteState => _remoteState;
  UiPartyGuestStatus? get partyGuestStatus => _partyGuestStatus;
  UiPartyGuestState? get partyGuestState => _partyGuestState;
  List<UiSourceProvider> get sourceProviders => _sourceProviders;
  List<UiSourceProvider> get enabledSourceProviders =>
      _sourceProviders.where((p) => p.enabled).toList();
  bool get hasEnabledSourceProviders =>
      _sourceProviders.any((p) => p.enabled);
  UiAutoBackupStatus? get autoBackupStatus => _autoBackupStatus;

  bool isFavorite(PlatformInt64 trackId) =>
      _favoriteIds.contains(trackId.toInt());

  bool get isCurrentFavorite {
    final path = _snapshot.current?.path;
    if (path == null) return false;
    return _favoritePaths.contains(path);
  }

  Future<void> init() async {
    if (Platform.isAndroid) {
      AndroidAudioBridge.instance.onToggleShuffle =
          () => unawaited(toggleShuffle());
      AndroidAudioBridge.instance.onToggleFavorite =
          () => unawaited(toggleCurrentFavorite());
    }
    try {
      final dirs = await _resolveDirectories();
      final snap = await initCore(dataDir: dirs.$1, cacheDir: dirs.$2);
      _applySnapshot(snap);

      _eventSub = subscribeEvents().listen(
        _handleEvent,
        onError: (Object error) {
          _lastError = error.toString();
          notifyListeners();
        },
      );

      _folders = await libraryFolders();
      _missingFolders = await rust_api.libraryMissingFolders();
      _isScanning = await libraryIsScanning();
      _offlineMode = await settingsGetOffline();
      _uiPrefs = await uiPrefsGet();
      AppStrings.setLanguage(_uiPrefs.language);

      await Future.wait([
        _refreshTracks(),
        _refreshAlbums(),
        _refreshArtists(),
        _refreshFavorites(),
        _refreshPlaylists(),
        _refreshPinned(),
        _refreshHome(),
        _refreshPodcasts(),
        _refreshProfiles(),
        _refreshSyncAndParty(),
        _refreshSourceProviders(),
      ]);

      _initialized = true;
      _initError = null;
      refreshDetectedSystemTools(notify: false);
      notifyListeners();

      unawaited(refreshOnlineStatus());
      unawaited(refreshDownloads());
      unawaited(refreshNetSettings());
      unawaited(refreshArtistEnrichStatus());
      unawaited(refreshMetadataEnrichStatus());
      unawaited(_refreshAutoBackupQuietly());
      unawaited(_checkForUpdateQuietly());
      if (_uiPrefs.scanOnStartup && _folders.isNotEmpty && !_isScanning) {
        unawaited(rescanLibrary());
      }
      if (DesktopTrayBridge.isDesktop) {
        DesktopTrayBridge.attach(
          onPlayPause: togglePause,
          onNext: next,
          onWindowVisibilityChanged: setAppInForeground,
        );
        unawaited(_loadCloseToTray());
        unawaited(_loadAutoProcessDownloads());
      }
    } catch (e) {
      _initError = e.toString();
      notifyListeners();
    }
  }

  Future<(String, String)> _resolveDirectories() async {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (appData != null &&
          appData.isNotEmpty &&
          localAppData != null &&
          localAppData.isNotEmpty) {
        final dataDir = '$appData\\io.github.r0madeus.neomodern';
        final cacheDir = '$localAppData\\io.github.r0madeus.neomodern';
        return (dataDir, cacheDir);
      }
    }
    final support = await getApplicationSupportDirectory();
    final cache = await getApplicationCacheDirectory();
    return (support.path, cache.path);
  }

  void _handleEvent(UiEvent event) {
    switch (event) {
      case UiEvent_State(:final field0):
        _applySnapshot(field0);
        notifyListeners();
      case UiEvent_Position(:final seconds, :final duration):
        _anchorPosition = seconds;
        _anchorTime = DateTime.now();
        if (duration != null && duration != _snapshot.durationSeconds) {
          _snapshot = _copySnapshotWith(
            positionSeconds: seconds,
            durationSeconds: duration,
          );
          if (_appInForeground) {
            notifyListeners();
          }
        }
        if (_appInForeground && !_seeking) {
          positionNotifier.value = seconds;
        }
      case UiEvent_LibraryChanged():
        unawaited(_onLibraryChanged());
      case UiEvent_ScanProgress(:final scanned, :final done):
        _isScanning = !done;
        _scannedCount = scanned.toInt();
        if (done) {
          _scanNotifyTimer?.cancel();
          _scanNotifyTimer = null;
          notifyListeners();
        } else {
          _scanNotifyTimer ??= Timer(const Duration(milliseconds: 200), () {
            _scanNotifyTimer = null;
            notifyListeners();
          });
        }
      case UiEvent_SyncChanged():
        unawaited(_onSyncChanged());
      case UiEvent_RemoteChanged():
        unawaited(_onRemoteChanged());
      case UiEvent_JamGuestChanged():
        unawaited(_onPartyGuestChanged());
      case UiEvent_DownloadsChanged():
        unawaited(_onDownloadsChanged());
      case UiEvent_ArtistScanProgress(
          :final running,
          :final total,
          :final done,
          :final current,
          :final error,
        ):
        _artistScanProgress = UiArtistScanProgress(
          running: running,
          done: done,
          total: total,
          updated: _artistScanProgress?.updated ?? 0,
          current: current,
          cancelled: _artistScanProgress?.cancelled ?? false,
          error: error,
        );
        notifyListeners();
        if (!running) {
          unawaited(refreshArtistEnrichStatus());
        }
      case UiEvent_MetadataEnrichProgress(
          :final running,
          :final total,
          :final done,
          :final updated,
          :final error,
        ):
        // Progress ticks every ~100 ms while a bulk pass runs; keep them on a
        // dedicated notifier so only the Settings section rebuilds instead of
        // the whole shell.
        metadataEnrichNotifier.value = UiMetadataEnrichStatus(
          running: running,
          total: total,
          done: done,
          updated: updated,
          error: error,
        );
      case UiEvent_ToolInstallProgress():
        break;
      case UiEvent_UpdateProgress(:final received, :final total):
        _updateDownloadReceived = received.toInt();
        _updateDownloadTotal = total?.toInt();
        notifyListeners();
      case UiEvent_Error(:final field0):
        _lastError = field0;
        notifyListeners();
    }
  }

  UiPlayerSnapshot _copySnapshotWith({
    double? positionSeconds,
    double? durationSeconds,
  }) {
    return UiPlayerSnapshot(
      status: _snapshot.status,
      currentIndex: _snapshot.currentIndex,
      current: _snapshot.current,
      queueLength: _snapshot.queueLength,
      queueVersion: _snapshot.queueVersion,
      positionSeconds: positionSeconds ?? _snapshot.positionSeconds,
      durationSeconds: durationSeconds ?? _snapshot.durationSeconds,
      volume: _snapshot.volume,
      shuffle: _snapshot.shuffle,
      repeat: _snapshot.repeat,
      replaygain: _snapshot.replaygain,
      gapless: _snapshot.gapless,
      wasapiExclusive: _snapshot.wasapiExclusive,
      eqEnabled: _snapshot.eqEnabled,
      eqPreampDb: _snapshot.eqPreampDb,
      eqGainsDb: _snapshot.eqGainsDb,
      crossfadeSeconds: _snapshot.crossfadeSeconds,
      playbackSpeed: _snapshot.playbackSpeed,
      audioDevice: _snapshot.audioDevice,
      sleepEndsAt: _snapshot.sleepEndsAt,
      sleepEndOfTrack: _snapshot.sleepEndOfTrack,
      previousTrack: _snapshot.previousTrack,
      nextTrack: _snapshot.nextTrack,
      context: _snapshot.context,
    );
  }

  Future<void> _onLibraryChanged() async {
    try {
      _folders = await libraryFolders();
      _missingFolders = await rust_api.libraryMissingFolders();
      _isScanning = await libraryIsScanning();
      _evictArtworkCaches();
      _currentTrackRow = null;
      _currentTrackRowPath = null;
      await Future.wait([
        _refreshTracks(),
        _refreshAlbums(),
        _refreshArtists(),
        _refreshFavorites(),
        _refreshPlaylists(),
        _refreshPinned(),
        _refreshHome(),
        _refreshPodcasts(),
        _refreshProfiles(),
        _refreshSyncAndParty(),
        _refreshSourceProviders(),
      ]);
      _refreshCurrentCover(_snapshot.current?.path, force: true);
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  void _applySnapshot(UiPlayerSnapshot snap) {
    final prevPath = _snapshot.current?.path;
    _snapshot = snap;
    if (snap.volume > 0) {
      _lastNonZeroVolume = snap.volume;
    }

    _anchorPosition = snap.positionSeconds;
    _anchorTime = DateTime.now();
    if (!_seeking) {
      positionNotifier.value = snap.positionSeconds;
    }

    if (snap.queueVersion != _cachedQueueVersion) {
      _cachedQueueVersion = snap.queueVersion;
      _queueCache.clear();
      _queuePagesLoading.clear();
    }

    if (snap.status == 'playing') {
      _startInterpTimer();
    } else {
      _stopInterpTimer();
    }

    if (snap.current?.path != prevPath) {
      _refreshCurrentCover(snap.current?.path);
      _currentLyrics = null;
      _lyricsOffsetMs = 0;
      _lyricsShareStatus = null;
      _lyricsTrackPath = snap.current?.path;
      _resolveCurrentPodcastEpisode(snap.current?.path);
      unawaited(refreshLyrics());
      unawaited(_refreshHome());
    }
  }

  bool _appInForeground = true;
  bool get appInForeground => _appInForeground;

  /// Pauses UI interpolation/tickers and releases decoded cover textures while
  /// backgrounded or hidden to desktop tray; restores live sync immediately
  /// when visible again.
  void setAppInForeground(bool inForeground) {
    if (_appInForeground == inForeground) return;
    _appInForeground = inForeground;
    unawaited(AndroidAudioBridge.instance.setForeground(inForeground));
    if (!inForeground) {
      _stopInterpTimer();
      if (DesktopTrayBridge.isDesktop) {
        try {
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();
        } catch (_) {
          // PaintingBinding may be uninitialized in headless unit tests.
        }
      }
    } else {
      if (!_seeking) {
        var pos = _anchorPosition;
        if (_snapshot.status == 'playing') {
          final elapsed =
              DateTime.now().difference(_anchorTime).inMilliseconds / 1000.0;
          pos = _anchorPosition + elapsed;
          final dur = _snapshot.durationSeconds;
          if (dur != null && dur > 0 && pos > dur) {
            pos = dur;
          }
        }
        positionNotifier.value = pos;
      }
      if (_snapshot.status == 'playing') {
        _startInterpTimer();
      }
    }
    notifyListeners();
  }

  void _startInterpTimer() {
    if (!_appInForeground || _interpTimer != null) return;
    _interpTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_seeking || _snapshot.status != 'playing') return;
      final elapsed =
          DateTime.now().difference(_anchorTime).inMilliseconds / 1000.0;
      var pos = _anchorPosition + elapsed;
      final dur = _snapshot.durationSeconds;
      if (dur != null && dur > 0 && pos > dur) {
        pos = dur;
      }
      positionNotifier.value = pos;
    });
  }

  void _stopInterpTimer() {
    _interpTimer?.cancel();
    _interpTimer = null;
  }

  void _refreshCurrentCover(String? path, {bool force = false}) {
    if (path == null) {
      _coverLookupPath = null;
      _currentCoverPath = null;
      _currentTrackRow = null;
      _currentTrackRowPath = null;
      return;
    }
    if (!force && path == _coverLookupPath) return;
    _coverLookupPath = path;
    _resolveCurrentTrackRow(path);
    _publishAndroidMetadata(path);
    unawaited(
      libraryTrackCover(path: path).then((cover) {
        if (_coverLookupPath == path && cover != _currentCoverPath) {
          _currentCoverPath = cover;
          _publishAndroidMetadata(path);
          notifyListeners();
        }
      }).catchError((_) {}),
    );
  }

  void _publishAndroidMetadata(String path) {
    if (!Platform.isAndroid) return;
    final cur = _snapshot.current;
    if (cur == null || cur.path != path) return;
    unawaited(
      AndroidAudioBridge.instance.updateMetadata(
        path: path,
        title: cur.title,
        artist: cur.artist,
        album: _currentPodcastEpisodeId != null
            ? cur.artist
            : _currentTrackRow?.album,
        coverPath: _currentCoverPath,
      ),
    );
  }

  void _resolveCurrentPodcastEpisode(String? path) {
    if (path == null || path.isEmpty) {
      _currentPodcastEpisodeId = null;
      return;
    }
    final lookupPath = path;
    unawaited(
      podcastEpisodeForPath(path: lookupPath).then((id) {
        if (_snapshot.current?.path != lookupPath) return;
        final next = id?.toInt();
        if (next != _currentPodcastEpisodeId) {
          _currentPodcastEpisodeId = next;
          if (Platform.isAndroid) _publishAndroidMetadata(lookupPath);
          notifyListeners();
        }
      }).catchError((_) {}),
    );
  }

  void _resolveCurrentTrackRow(String path) {
    _currentTrackRowPath = path;
    for (final row in _trackCache.values) {
      if (row.path == path) {
        _currentTrackRow = row;
        return;
      }
    }
    for (final row in _favoriteTracks) {
      if (row.path == path) {
        _currentTrackRow = row;
        return;
      }
    }
    _currentTrackRow = null;
    final title = _snapshot.current?.title.trim();
    if (title == null || title.isEmpty || !_initialized) return;
    unawaited(
      libraryTracksPage(offset: 0, limit: 25, search: title).then((rows) {
        if (_currentTrackRowPath != path) return;
        for (final row in rows) {
          if (row.path == path) {
            _currentTrackRow = row;
            notifyListeners();
            break;
          }
        }
      }).catchError((_) {}),
    );
  }

  /// Resolves the library `albumId` for a queue/playing [UiTrackInfo],
  /// checking in-memory caches first and falling back to a quick title query.
  Future<PlatformInt64?> resolveAlbumIdForTrack(UiTrackInfo item) async {
    if (_currentTrackRowPath == item.path && _currentTrackRow?.albumId != null) {
      return _currentTrackRow!.albumId;
    }
    for (final row in _trackCache.values) {
      if (row.path == item.path) return row.albumId;
    }
    for (final row in _favoriteTracks) {
      if (row.path == item.path) return row.albumId;
    }
    final title = item.title.trim();
    if (title.isEmpty || !_initialized) return null;
    try {
      final rows = await libraryTracksPage(offset: 0, limit: 25, search: title);
      for (final row in rows) {
        if (row.path == item.path) return row.albumId;
      }
    } catch (_) {}
    return null;
  }

  void clearError() {
    _lastError = null;
    notifyListeners();
  }

  // Player controls
  Future<void> togglePause() async {
    await _runPlayerCmd(playerTogglePause);
  }

  Future<void> next() async {
    await _runPlayerCmd(playerNext);
  }

  Future<void> previous() async {
    await _runPlayerCmd(playerPrevious);
  }

  void beginSeekDrag() {
    _seeking = true;
  }

  void updateSeekDrag(double seconds) {
    positionNotifier.value = seconds;
  }

  Future<void> endSeekDrag(double seconds) async {
    _seeking = false;
    await seek(seconds);
  }

  Future<void> seek(double seconds) async {
    final dur = _snapshot.durationSeconds;
    final clamped =
        dur != null ? seconds.clamp(0.0, dur) : seconds.clamp(0.0, double.infinity);
    await _runPlayerCmd(() => playerSeek(seconds: clamped));
  }

  Future<void> seekRelative(double deltaSeconds) async {
    if (_snapshot.current == null) return;
    await seek(positionNotifier.value + deltaSeconds);
  }

  Future<void> setVolume(double percent) async {
    await _runPlayerCmd(() => playerSetVolume(percent: percent));
  }

  Future<void> toggleMute() async {
    if (_snapshot.volume > 0) {
      _lastNonZeroVolume = _snapshot.volume;
      await setVolume(0);
    } else {
      await setVolume(_lastNonZeroVolume > 0 ? _lastNonZeroVolume : 100);
    }
  }

  Future<void> toggleShuffle() async {
    await _runPlayerCmd(() => playerSetShuffle(enabled: !_snapshot.shuffle));
  }

  Future<void> cycleRepeat() async {
    final nextMode = switch (_snapshot.repeat) {
      'off' => 'all',
      'all' => 'one',
      _ => 'off',
    };
    await _runPlayerCmd(() => playerSetRepeat(mode: nextMode));
  }

  Future<void> playIndex(int index) async {
    await _runPlayerCmd(() => playerPlayIndex(index: index));
  }

  Future<void> playTracks(
    List<String> paths,
    int startIndex, {
    String? context,
  }) async {
    await _runPlayerCmd(
      () => playerPlayTracks(
        paths: paths,
        startIndex: startIndex,
        context: context,
      ),
    );
  }

  Future<void> playTracksShuffled(
    List<String> paths, {
    String? context,
  }) async {
    if (paths.isEmpty) return;
    await _runPlayerCmd(() => playerSetShuffle(enabled: true));
    await _runPlayerCmd(
      () => playerPlayTracks(
        paths: paths,
        startIndex: 0,
        context: context,
      ),
    );
  }

  Future<UiFolderBrowsePage?> browseFolder(String? folderPath) async {
    try {
      return await libraryBrowseFolder(folderPath: folderPath);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<bool> hideTrack(PlatformInt64 trackId, {bool hidden = true}) async {
    try {
      await librarySetTrackHidden(trackId: trackId, hidden: hidden);
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<List<UiTrackRow>?> listHiddenTracks() async {
    try {
      return await libraryListHiddenTracks();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiTrashedTrackRow?> trashTrack(PlatformInt64 trackId) async {
    try {
      final row = await libraryTrashTrack(trackId: trackId);
      if (row != null) {
        await _onLibraryChanged();
      }
      return row;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<List<UiTrashedTrackRow>?> listTrashedTracks() async {
    try {
      return await libraryListTrashedTracks();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<bool> restoreTrashedTrack(PlatformInt64 trashId) async {
    try {
      final restored = await libraryRestoreTrashedTrack(trashId: trashId);
      if (restored) {
        await _onLibraryChanged();
      }
      return restored;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<bool> deleteTrashedTrackPermanently(PlatformInt64 trashId) async {
    try {
      return await libraryDeleteTrashedTrackPermanently(trashId: trashId);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<int?> emptyTrash() async {
    try {
      final count = await libraryEmptyTrash();
      return count.toInt();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<int> getTrashAutoPurgeDays() async {
    try {
      return await appGetTrashAutoPurgeDays();
    } catch (_) {
      return 30;
    }
  }

  Future<int?> setTrashAutoPurgeDays(int days) async {
    try {
      return await appSetTrashAutoPurgeDays(days: days);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<List<UiTransferTrackInfo>?> transferSearch(
    String query, {
    int limit = 40,
  }) async {
    try {
      return await syncTransferSearch(query: query, limit: limit);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<String?> transferPullTrack(PlatformInt64 trackId) async {
    try {
      return await syncTransferPullTrack(trackId: trackId);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  bool get hasConnectedComputer =>
      _syncStatus?.peers.any((p) => p.connected && p.kind == 'computer') ??
      false;

  Future<String?> transferPushTrack(PlatformInt64 trackId) async {
    try {
      return await syncTransferPushTrack(trackId: trackId);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> playAllFromSearch(int startIndex) async {
    final query = _trackSearch.trim();
    await _runPlayerCmd(
      () => libraryPlayAll(
        startIndex: startIndex,
        search: query.isEmpty ? null : query,
        sortBy: _trackSortBy,
        sortDir: _trackSortDir,
      ),
    );
  }

  Future<void> playAlbum(
    PlatformInt64 albumId,
    int startIndex, {
    bool shuffle = false,
  }) async {
    await _runPlayerCmd(
      () => libraryPlayAlbum(
        albumId: albumId,
        startIndex: startIndex,
        shuffle: shuffle,
      ),
    );
  }

  // Queue operations
  Future<void> enqueueTracks(List<String> paths) async {
    await _runPlayerCmd(() => queueEnqueue(paths: paths));
  }

  Future<void> enqueueManyTracks(List<String> paths) async {
    if (paths.isEmpty) return;
    await _runPlayerCmd(() => queueEnqueueMany(paths: paths));
  }

  Future<void> insertNextTracks(List<String> paths) async {
    await _runPlayerCmd(() => queueInsertNext(paths: paths));
  }

  Future<void> removeFromQueue(int index) async {
    await _runPlayerCmd(() => queueRemove(index: index));
  }

  Future<void> moveQueueItem(int from, int to) async {
    if (from == to) return;
    await _runPlayerCmd(() => queueMove(from: from, to: to));
  }

  Future<void> clearQueuedTracks() async {
    await _runPlayerCmd(queueClearQueued);
  }

  // Playback settings & offline mode
  Future<void> setReplaygain(String mode) async {
    await _runPlayerCmd(() => playerSetReplaygain(mode: mode));
  }

  Future<void> setGapless(bool enabled) async {
    await _runPlayerCmd(() => playerSetGapless(enabled: enabled));
  }

  Future<void> setWasapiExclusive(bool enabled) async {
    await _runPlayerCmd(() => playerSetWasapiExclusive(enabled: enabled));
  }

  Future<void> setEqualizer({
    required bool enabled,
    required double preampDb,
    required List<double> gainsDb,
  }) async {
    await _runPlayerCmd(
      () => playerSetEqualizer(
        enabled: enabled,
        preampDb: preampDb,
        gainsDb: gainsDb,
      ),
    );
  }

  Future<void> setCrossfade(double seconds) async {
    await _runPlayerCmd(() => playerSetCrossfade(seconds: seconds));
  }

  Future<void> setPlaybackSpeed(double speed) async {
    await _runPlayerCmd(() => playerSetPlaybackSpeed(speed: speed));
  }

  Future<List<UiAudioOutputDevice>> listAudioDevices() async {
    try {
      return await playerListAudioDevices();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return const [];
    }
  }

  Future<void> setAudioDevice(String name) async {
    await _runPlayerCmd(() => playerSetAudioDevice(name: name));
  }

  Future<void> setSleepTimer({double? minutes, bool endOfTrack = false}) async {
    await _runPlayerCmd(
      () => playerSetSleepTimer(minutes: minutes, endOfTrack: endOfTrack),
    );
  }

  Future<void> setOfflineMode(bool enabled) async {
    if (!_initialized) return;
    try {
      final settings = await appSetOfflineMode(enabled: enabled);
      _applyNetSettings(settings);
      notifyListeners();
      if (!enabled &&
          _snapshot.current != null &&
          _currentLyrics?.found != true) {
        unawaited(refreshLyrics());
      }
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> _runPlayerCmd(Future<UiPlayerSnapshot> Function() fn) async {
    try {
      final snap = await fn();
      _applySnapshot(snap);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  // Home & Mixes
  Future<void> refreshHome() async {
    try {
      await _refreshHome();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> _refreshHome() async {
    _homeFeed = await libraryHome();
  }

  Future<void> _refreshPodcasts() async {
    try {
      final shows = await podcastSubscriptions();
      List<UiPodcastEpisode> continueEpisodes = const [];
      List<UiPodcastEpisode> latestEpisodes = const [];
      try {
        final cont = await podcastLatestEpisodes(
          offset: 0,
          limit: 8,
          filter: 'inProgress',
        );
        continueEpisodes = cont.items;
      } catch (_) {}
      try {
        final latest = await podcastLatestEpisodes(
          offset: 0,
          limit: 8,
          filter: 'all',
        );
        latestEpisodes = latest.items;
      } catch (_) {}
      _podcastShows = shows;
      _podcastContinue = continueEpisodes;
      _podcastLatest = latestEpisodes;
    } catch (_) {
      // Podcast tables may not be reachable before init or offline; keep the
      // previous snapshot instead of failing the whole home refresh.
    }
  }

  Future<void> refreshPodcastHome() async {
    await _refreshPodcasts();
    notifyListeners();
  }

  Future<UiHomeMixDetail?> fetchHomeMixDetail(String mixId) {
    return libraryHomeMixDetail(mixId: mixId);
  }

  Future<void> playHomeMix(String mixId, {String? startPath}) async {
    if (startPath == null) {
      await _runPlayerCmd(() => libraryPlayHomeMix(mixId: mixId));
    } else {
      await _runPlayerCmd(
        () => libraryPlayHomeMixFrom(mixId: mixId, startPath: startPath),
      );
    }
  }

  Future<UiPlaylistInfo?> saveHomeMix(String mixId, String name) async {
    try {
      final info = await librarySaveHomeMix(mixId: mixId, name: name);
      await _refreshPlaylists();
      notifyListeners();
      return info;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  // Favorites
  Future<void> _refreshFavorites() async {
    final ids = await favoritesList();
    final tracks = await favoritesTracks();
    _favoriteIds
      ..clear()
      ..addAll(ids.map((id) => id.toInt()));
    _favoriteTracks = tracks;
    _favoritePaths
      ..clear()
      ..addAll(tracks.map((t) => t.path));
  }

  Future<void> toggleFavorite(PlatformInt64 trackId) async {
    try {
      await favoritesToggle(trackId: trackId);
      await Future.wait([_refreshFavorites(), _refreshHome()]);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setManyFavorites(
    List<PlatformInt64> trackIds,
    bool favorite,
  ) async {
    if (trackIds.isEmpty) return;
    try {
      await favoritesSetMany(
        trackIds: Int64List.fromList(trackIds.map((e) => e.toInt()).toList()),
        favorite: favorite,
      );
      await Future.wait([_refreshFavorites(), _refreshHome()]);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> toggleCurrentFavorite() async {
    final path = _snapshot.current?.path;
    if (path == null) return;
    try {
      await favoritesToggleByPath(path: path);
      await Future.wait([_refreshFavorites(), _refreshHome()]);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> playFavorites(int startIndex, {bool shuffle = false}) async {
    if (shuffle) {
      await _runPlayerCmd(() => playerSetShuffle(enabled: true));
    }
    await _runPlayerCmd(() => favoritesPlay(startIndex: startIndex));
  }

  // Playlists
  Future<void> _refreshPlaylists() async {
    _playlists = await playlistsList();
  }

  Future<UiPlaylistInfo?> createPlaylist(String name) async {
    try {
      final info = await playlistsCreate(name: name);
      await _refreshPlaylists();
      _libraryRevision++;
      notifyListeners();
      return info;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> renamePlaylist(PlatformInt64 id, String name) async {
    try {
      await playlistsRename(id: id, name: name);
      await Future.wait([_refreshPlaylists(), _refreshPinned()]);
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> deletePlaylist(PlatformInt64 id) async {
    try {
      await playlistsDelete(id: id);
      await Future.wait([_refreshPlaylists(), _refreshPinned()]);
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<List<UiTrackRow>> fetchPlaylistTracks(PlatformInt64 id) {
    return playlistsTracks(id: id);
  }

  Future<void> addTracksToPlaylist(
    PlatformInt64 playlistId,
    List<PlatformInt64> trackIds,
  ) async {
    try {
      await playlistsAddTracks(
        id: playlistId,
        trackIds: Int64List.fromList(trackIds.map((e) => e.toInt()).toList()),
      );
      await _refreshPlaylists();
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> removeTrackFromPlaylist(
    PlatformInt64 playlistId,
    int position,
  ) async {
    try {
      await playlistsRemoveTrack(id: playlistId, position: position);
      await _refreshPlaylists();
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> movePlaylistTrack(
    PlatformInt64 playlistId,
    int from,
    int to,
  ) async {
    if (from == to) return;
    try {
      await playlistsMoveTrack(playlistId: playlistId, from: from, to: to);
      await _refreshPlaylists();
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setPlaylistCover(
    PlatformInt64 playlistId,
    String mode,
    String? value,
  ) async {
    try {
      await playlistsSetCover(
        playlistId: playlistId,
        mode: mode,
        value: value,
      );
      await Future.wait([_refreshPlaylists(), _refreshPinned()]);
      _coverColorCache.clear();
      _coverColorLoading.clear();
      _trackCoverCache.clear();
      _trackCoverLoading.clear();
      _currentTrackRow = null;
      _currentTrackRowPath = null;
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<int> exportPlaylistM3u(PlatformInt64 playlistId, String destPath) {
    return playlistsExportM3U(playlistId: playlistId, destPath: destPath);
  }

  Future<UiPlaylistInfo?> importPlaylistM3u(
    String srcPath,
    String name,
  ) async {
    try {
      final info = await playlistsImportM3U(srcPath: srcPath, name: name);
      await _refreshPlaylists();
      _libraryRevision++;
      notifyListeners();
      return info;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> refreshPlaylists() async {
    await _refreshPlaylists();
    _libraryRevision++;
    notifyListeners();
  }

  Future<void> refreshFavorites() async {
    await _refreshFavorites();
    _libraryRevision++;
    notifyListeners();
  }

  Future<void> notifyLibraryChanged() async {
    await refreshHome();
    notifyListeners();
  }

  void reportError(String message) {
    _lastError = message;
    notifyListeners();
  }

  Future<void> playPlaylist(
    PlatformInt64 playlistId,
    int startIndex, {
    bool shuffle = false,
  }) async {
    if (shuffle) {
      await _runPlayerCmd(() => playlistsPlayShuffled(id: playlistId));
    } else {
      await _runPlayerCmd(
        () => playlistsPlay(id: playlistId, startIndex: startIndex),
      );
    }
  }

  // Artists
  Future<void> setArtistSearch(String query) async {
    if (_artistSearch == query) return;
    _artistSearch = query;
    await _refreshArtists();
    notifyListeners();
  }

  Future<void> _refreshArtists() async {
    _artistQueryEpoch++;
    final epoch = _artistQueryEpoch;
    _artistCache.clear();
    _artistPagesLoading.clear();
    final q = _artistSearch.trim();
    final count = await libraryArtistCount(search: q.isEmpty ? null : q);
    if (epoch != _artistQueryEpoch) return;
    _artistCount = count;
    await _loadArtistPage(0, epoch);
  }

  UiArtistRow? artistAt(int index) {
    final cached = _artistCache[index];
    if (cached != null) return cached;
    final pageStart = (index ~/ _artistPageSize) * _artistPageSize;
    if (!_artistPagesLoading.contains(pageStart)) {
      unawaited(_loadArtistPage(pageStart, _artistQueryEpoch));
    }
    return null;
  }

  Future<void> _loadArtistPage(int offset, int epoch) async {
    if (_artistPagesLoading.contains(offset)) return;
    _artistPagesLoading.add(offset);
    try {
      final q = _artistSearch.trim();
      final items = await libraryArtistsPage(
        offset: offset,
        limit: _artistPageSize,
        search: q.isEmpty ? null : q,
      );
      if (epoch != _artistQueryEpoch) return;
      for (var i = 0; i < items.length; i++) {
        _artistCache[offset + i] = items[i];
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    } finally {
      _artistPagesLoading.remove(offset);
    }
  }

  Future<UiArtistDetail?> fetchArtistDetail(String name) {
    return libraryArtistDetail(name: name);
  }

  Future<void> playArtist(
    String name, {
    int startIndex = 0,
    bool shuffle = false,
  }) async {
    await _runPlayerCmd(
      () => libraryPlayArtistFrom(
        name: name,
        startIndex: startIndex,
        shuffle: shuffle,
      ),
    );
  }

  // Lyrics
  Future<void> refreshLyrics() => _loadLyrics(force: false);

  Future<void> refreshLyricsForCurrent() => _loadLyrics(force: true);

  Future<void> _loadLyrics({required bool force}) async {
    if (!_initialized) return;
    final current = _snapshot.current;
    if (current == null) {
      _currentLyrics = null;
      _lyricsTrackPath = null;
      _lyricsLoading = false;
      notifyListeners();
      return;
    }
    final targetPath = current.path;
    _lyricsTrackPath = targetPath;
    _lyricsLoading = true;
    notifyListeners();
    try {
      final res = await (force
          ? lyricsForTrackRefresh(
              path: current.path,
              title: current.title,
              artist: current.artist,
              album: '',
              durationSecs: _snapshot.durationSeconds,
            )
          : lyricsForTrack(
              path: current.path,
              title: current.title,
              artist: current.artist,
              album: '',
              durationSecs: _snapshot.durationSeconds,
            ));
      if (_lyricsTrackPath != targetPath) return;
      _currentLyrics = res;
    } catch (e) {
      if (_lyricsTrackPath != targetPath) return;
      _currentLyrics = null;
      _lastError = e.toString();
    } finally {
      if (_lyricsTrackPath == targetPath) {
        _lyricsLoading = false;
        notifyListeners();
      }
    }
  }

  Future<UiBulkSaveOutcome?> saveCachedLyrics() async {
    if (!_initialized) return null;
    try {
      return await lyricsSaveCached();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> attachLyricsFile(String audioPath, String lrcPath) async {
    if (!_initialized) return;
    try {
      final res = await lyricsAttachFile(
        audioPath: audioPath,
        lrcPath: lrcPath,
      );
      if (_snapshot.current?.path == audioPath) {
        _currentLyrics = res;
        _lyricsTrackPath = audioPath;
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshLyricsCoverage() async {
    if (!_initialized) return;
    try {
      _lyricsCoverage = await rust_api.lyricsCoverage();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshLyricsShareStatus() async {
    if (!_initialized) return;
    try {
      _lyricsShareStatus = await rust_api.lyricsShareStatus();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> shareLyrics() async {
    if (!_initialized) return;
    try {
      _lyricsShareStatus = await rust_api.lyricsShare();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> cancelLyricsShare() async {
    if (!_initialized) return;
    try {
      await lyricsShareCancel();
      _lyricsShareStatus = await rust_api.lyricsShareStatus();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  // Listening Stats (Recap)
  Future<UiStatsSummary> fetchStats({int? days}) {
    return listeningStats(days: days);
  }

  Future<UiStatsSummary> fetchStatsRange({
    int? fromMs,
    int? toMs,
    bool sortByPlays = false,
  }) {
    return listeningStatsRange(
      fromMs: fromMs != null ? PlatformInt64Util.from(fromMs) : null,
      toMs: toMs != null ? PlatformInt64Util.from(toMs) : null,
      sortByPlays: sortByPlays,
    );
  }

  Future<void> clearListeningHistory() async {
    await listeningHistoryClear();
    await _refreshHome();
    notifyListeners();
  }

  Future<UiPlaylistInfo?> saveTracksAsPlaylist(
    String name,
    List<PlatformInt64> trackIds,
  ) async {
    try {
      final info = await playlistsCreate(name: name);
      if (trackIds.isNotEmpty) {
        await playlistsAddTracks(
          id: info.id,
          trackIds:
              Int64List.fromList(trackIds.map((e) => e.toInt()).toList()),
        );
      }
      await _refreshPlaylists();
      notifyListeners();
      return info;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  // Genres & Search
  Future<List<UiGenreInfo>> fetchGenres() {
    return libraryGenres();
  }

  Future<UiGenreDetail> fetchGenreDetail(String genre) {
    return libraryGenreDetail(genre: genre);
  }

  Future<List<UiTrackRow>> fetchGenreTracksPage(
    String genre, {
    int offset = 0,
    int limit = 100,
  }) {
    return libraryGenreTracksPage(genre: genre, offset: offset, limit: limit);
  }

  Future<void> playGenre(
    String genre, {
    bool shuffle = false,
    int startIndex = 0,
  }) async {
    await _runPlayerCmd(
      () => libraryPlayGenre(
        genre: genre,
        shuffle: shuffle,
        startIndex: startIndex,
      ),
    );
  }

  Future<List<UiArtistRow>> searchArtists(String query, {int limit = 12}) {
    final q = query.trim();
    return libraryArtistsPage(
      offset: 0,
      limit: limit,
      search: q.isEmpty ? null : q,
    );
  }

  Future<List<UiAlbumRow>> searchAlbums(String query, {int limit = 12}) {
    final q = query.trim();
    return libraryAlbumsPage(
      offset: 0,
      limit: limit,
      search: q.isEmpty ? null : q,
    );
  }

  Future<List<UiTrackRow>> searchTracks(String query, {int limit = 25}) {
    final q = query.trim();
    return libraryTracksPage(
      offset: 0,
      limit: limit,
      search: q.isEmpty ? null : q,
    );
  }

  // Library search & virtualized paging
  String _trackSortBy = 'artist';
  String _trackSortDir = 'asc';

  String get trackSortBy => _trackSortBy;
  String get trackSortDir => _trackSortDir;

  Future<void> setTrackSort(String by, {String? dir}) async {
    final nextDir = dir ??
        (_trackSortBy == by
            ? (_trackSortDir == 'asc' ? 'desc' : 'asc')
            : (by == 'added' ? 'desc' : 'asc'));
    if (_trackSortBy == by && _trackSortDir == nextDir) return;
    _trackSortBy = by;
    _trackSortDir = nextDir;
    await _refreshTracks();
    notifyListeners();
  }

  Future<void> setTrackSearch(String query) async {
    if (_trackSearch == query) return;
    _trackSearch = query;
    await _refreshTracks();
    notifyListeners();
  }

  Future<void> _refreshTracks() async {
    _trackQueryEpoch++;
    final epoch = _trackQueryEpoch;
    _trackCache.clear();
    _trackPagesLoading.clear();
    final q = _trackSearch.trim();
    final count = await libraryTrackCount(search: q.isEmpty ? null : q);
    if (epoch != _trackQueryEpoch) return;
    _trackCount = count;
    await _loadTrackPage(0, epoch);
  }

  UiTrackRow? trackAt(int index) {
    final cached = _trackCache[index];
    if (cached != null) return cached;
    final pageStart = (index ~/ _pageSize) * _pageSize;
    if (!_trackPagesLoading.contains(pageStart)) {
      unawaited(_loadTrackPage(pageStart, _trackQueryEpoch));
    }
    return null;
  }

  Future<void> _loadTrackPage(int offset, int epoch) async {
    if (_trackPagesLoading.contains(offset)) return;
    _trackPagesLoading.add(offset);
    try {
      final q = _trackSearch.trim();
      final items = await libraryTracksPage(
        offset: offset,
        limit: _pageSize,
        search: q.isEmpty ? null : q,
        sortBy: _trackSortBy,
        sortDir: _trackSortDir,
      );
      if (epoch != _trackQueryEpoch) return;
      for (var i = 0; i < items.length; i++) {
        _trackCache[offset + i] = items[i];
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    } finally {
      _trackPagesLoading.remove(offset);
    }
  }

  Future<void> setAlbumSearch(String query) async {
    if (_albumSearch == query) return;
    _albumSearch = query;
    await _refreshAlbums();
    notifyListeners();
  }

  Future<void> _refreshAlbums() async {
    _albumQueryEpoch++;
    final epoch = _albumQueryEpoch;
    _albumCache.clear();
    _albumPagesLoading.clear();
    final q = _albumSearch.trim();
    final count = await libraryAlbumCount(search: q.isEmpty ? null : q);
    if (epoch != _albumQueryEpoch) return;
    _albumCount = count;
    await _loadAlbumPage(0, epoch);
  }

  UiAlbumRow? albumAt(int index) {
    final cached = _albumCache[index];
    if (cached != null) return cached;
    final pageStart = (index ~/ _albumPageSize) * _albumPageSize;
    if (!_albumPagesLoading.contains(pageStart)) {
      unawaited(_loadAlbumPage(pageStart, _albumQueryEpoch));
    }
    return null;
  }

  Future<void> _loadAlbumPage(int offset, int epoch) async {
    if (_albumPagesLoading.contains(offset)) return;
    _albumPagesLoading.add(offset);
    try {
      final q = _albumSearch.trim();
      final items = await libraryAlbumsPage(
        offset: offset,
        limit: _albumPageSize,
        search: q.isEmpty ? null : q,
      );
      if (epoch != _albumQueryEpoch) return;
      for (var i = 0; i < items.length; i++) {
        _albumCache[offset + i] = items[i];
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    } finally {
      _albumPagesLoading.remove(offset);
    }
  }

  Future<UiAlbumDetail?> fetchAlbumDetail(PlatformInt64 albumId) {
    return libraryAlbumDetail(albumId: albumId);
  }

  UiTrackInfo? queueTrackAt(int index) {
    final cached = _queueCache[index];
    if (cached != null) return cached;
    final pageStart = (index ~/ _pageSize) * _pageSize;
    if (!_queuePagesLoading.contains(pageStart)) {
      unawaited(_loadQueuePage(pageStart, _cachedQueueVersion));
    }
    return null;
  }

  Future<void> _loadQueuePage(int offset, BigInt version) async {
    if (_queuePagesLoading.contains(offset)) return;
    _queuePagesLoading.add(offset);
    try {
      final items = await queuePage(offset: offset, limit: _pageSize);
      if (version != _cachedQueueVersion) return;
      for (var i = 0; i < items.length; i++) {
        _queueCache[offset + i] = items[i];
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    } finally {
      _queuePagesLoading.remove(offset);
    }
  }

  // Folders
  Future<void> addFolder(String path) async {
    try {
      _folders = await libraryAddFolder(path: path);
      _missingFolders = await rust_api.libraryMissingFolders();
      _isScanning = await libraryIsScanning();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> removeFolder(PlatformInt64 id) async {
    try {
      _folders = await libraryRemoveFolder(id: id);
      _missingFolders = await rust_api.libraryMissingFolders();
      await _onLibraryChanged();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> rescanLibrary() async {
    try {
      await libraryScan();
      _isScanning = await libraryIsScanning();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  // Profiles & PIN
  Future<void> _refreshProfiles() async {
    _profilesState = await profilesList();
  }

  Future<void> refreshProfiles() async {
    try {
      await _refreshProfiles();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<String?> createProfile(String name) async {
    try {
      _profilesState = await profileCreate(name: name);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> renameProfile(PlatformInt64 id, String name) async {
    try {
      _profilesState = await profileRename(id: id, name: name);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> deleteProfile(PlatformInt64 id) async {
    try {
      _profilesState = await profileDelete(id: id);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> switchProfile(PlatformInt64 id, {String? pin}) async {
    try {
      final snap = await profileSwitch(id: id, pin: pin);
      _applySnapshot(snap);
      await Future.wait([
        _refreshProfiles(),
        _refreshSyncAndParty(),
        _refreshFavorites(),
        _refreshPlaylists(),
        _refreshPinned(),
        _refreshHome(),
      ]);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> setProfilePin(PlatformInt64 id, String? pin) async {
    try {
      _profilesState = await profileSetPin(id: id, pin: pin);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<String?> unlockActiveProfile(String pin) async {
    try {
      _profilesState = await profileUnlock(pin: pin);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  // Local Network Sync & Party Queue
  Future<void> _refreshSyncAndParty() async {
    final results = await Future.wait([
      rust_api.syncStatus(),
      rust_api.partyStatus(),
      rust_api.partyGuestStatus(),
      rust_api.partyGuestState(),
      rust_api.syncRemoteState(),
    ]);
    _syncStatus = results[0] as UiSyncStatus;
    _partyStatus = results[1] as UiPartyStatus;
    _partyGuestStatus = results[2] as UiPartyGuestStatus;
    _partyGuestState = results[3] as UiPartyGuestState?;
    _remoteState = results[4] as UiRemoteState?;
    if (_syncStatus?.pairingState != 'open') {
      _pairingOpen = null;
    }
  }

  Future<void> _onSyncChanged() async {
    try {
      await _refreshSyncAndParty();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _onRemoteChanged() async {
    try {
      _remoteState = await rust_api.syncRemoteState();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _onPartyGuestChanged() async {
    try {
      final results = await Future.wait([
        rust_api.partyGuestStatus(),
        rust_api.partyGuestState(),
      ]);
      _partyGuestStatus = results[0] as UiPartyGuestStatus;
      _partyGuestState = results[1] as UiPartyGuestState?;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshSyncAndParty() async {
    try {
      await _refreshSyncAndParty();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setAllowPhoneConnections(bool allow) async {
    try {
      _syncStatus = await syncSetAllowPhoneConnections(allow: allow);
      if (!allow) {
        _pairingOpen = null;
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<String?> setDeviceName(String name) async {
    try {
      _syncStatus = await syncSetDeviceName(name: name);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<void> openPairing() async {
    try {
      _pairingOpen = await syncPairOpen();
      _syncStatus = await rust_api.syncStatus();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> closePairing() async {
    try {
      _pairingOpen = null;
      _syncStatus = await syncPairClose();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> removeSyncPeer(String peerId) async {
    try {
      _syncStatus = await syncRemovePeer(peerId: peerId);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> triggerSyncNow() async {
    try {
      _syncStatus = await syncNow();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  /// Pairs this device with a host running NeoModern on the same LAN using
  /// its `IP:port` address and 6-digit pairing code. Returns `null` on success
  /// or an error string on failure.
  Future<String?> connectPair(String address, String code) async {
    try {
      _syncStatus = await syncConnectPair(address: address, code: code);
      notifyListeners();
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  /// Pairs this device using a scanned QR pairing link payload. Returns `null`
  /// on success or an error string on failure.
  Future<String?> connectPairLink(String linkText) async {
    try {
      _syncStatus = await syncConnectPairLink(linkText: linkText);
      notifyListeners();
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<void> setPartyEnabled(bool enabled) async {
    try {
      _partyStatus = await partySetEnabled(enabled: enabled);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> startParty() async {
    try {
      _partyStatus = await partyStart();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> endParty() async {
    try {
      _partyStatus = await partyEnd();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> newPartyCode() async {
    try {
      _partyStatus = await partyNewCode();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> removePartyGuest(String id) async {
    try {
      _partyStatus = await partyRemoveGuest(id: id);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setPartyListenTogether(bool enabled) async {
    try {
      _partyStatus = await partySetListenTogether(enabled: enabled);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<List<UiFoundComputer>> discoverSyncComputers() async {
    try {
      return await syncDiscover();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return const [];
    }
  }

  Future<String?> forgetSyncComputer() async {
    try {
      _syncStatus = await syncForget();
      _remoteState = null;
      notifyListeners();
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<String?> decideSyncGuard(String peerId, bool apply) async {
    try {
      _syncStatus = await syncGuardDecide(peerId: peerId, apply: apply);
      notifyListeners();
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<String?> sendRemoteCommand(
    String kind, {
    double? seconds,
    double? percent,
    bool? on,
    String? repeatMode,
    int? index,
    BigInt? queueVersion,
  }) async {
    try {
      await syncRemoteCommand(
        kind: kind,
        seconds: seconds,
        percent: percent,
        on_: on,
        repeatMode: repeatMode,
        index: index,
        queueVersion: queueVersion,
      );
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<UiRemoteQueuePage?> fetchRemoteQueuePage({
    int offset = 0,
    int limit = 40,
    bool upNext = true,
  }) async {
    try {
      return await syncRemoteQueuePage(
        offset: offset,
        limit: limit,
        upNext: upNext,
      );
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> setPartyGuestEnabled(bool enabled) async {
    try {
      _partyGuestStatus = await partyGuestSetEnabled(enabled: enabled);
      if (!enabled) {
        _partyGuestState = null;
      }
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<String?> joinPartyGuest({
    String? address,
    required String code,
  }) async {
    try {
      _partyGuestStatus = await partyGuestJoin(
        address: address?.trim().isEmpty == true ? null : address?.trim(),
        code: code,
      );
      _partyGuestState = await rust_api.partyGuestState();
      notifyListeners();
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<String?> joinPartyGuestLink(String linkText) async {
    try {
      _partyGuestStatus = await partyGuestJoinLink(linkText: linkText);
      _partyGuestState = await rust_api.partyGuestState();
      notifyListeners();
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<void> leavePartyGuest() async {
    try {
      _partyGuestStatus = await partyGuestLeave();
      _partyGuestState = null;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<UiPartySearchPage?> searchPartyGuest(
    String query, {
    int offset = 0,
    int limit = 30,
  }) async {
    try {
      return await partyGuestSearch(
        query: query,
        offset: offset,
        limit: limit,
      );
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<String?> addPartyGuestTrack(int trackId) async {
    try {
      await partyGuestAdd(trackId: trackId);
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<List<UiPartyOnlineTrack>?> searchPartyGuestOnline(
    String query, {
    int limit = 25,
  }) async {
    try {
      return await partyGuestSearchOnline(query: query, limit: limit);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<String?> addPartyGuestOnlineTrack(UiPartyOnlineTrack track) async {
    try {
      await partyGuestAddOnline(track: track);
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<String?> uploadPartyGuestTrack(int trackId) async {
    try {
      await partyGuestUploadTrack(trackId: trackId);
      return null;
    } catch (e) {
      final err = e.toString();
      _lastError = err;
      notifyListeners();
      return err;
    }
  }

  Future<UiProblemReport?> buildProblemReport() async {
    try {
      final version = _updateInfo?.currentVersion ?? '0.17.1';
      return await diagnosticsBuildReport(appVersion: version);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  // External Sources
  Future<void> _refreshSourceProviders() async {
    _sourceProviders = await sourceProvidersList();
  }

  Future<String?> addSourceProvider(String name, String baseUrl) async {
    try {
      _sourceProviders = await sourceProviderAdd(name: name, baseUrl: baseUrl);
      notifyListeners();
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  Future<void> removeSourceProvider(String id) async {
    try {
      _sourceProviders = await sourceProviderRemove(id: id);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> toggleSourceProvider(String id, bool enabled) async {
    try {
      _sourceProviders = await sourceProviderToggle(id: id, enabled: enabled);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<List<UiExternalTrack>> searchExternalSource(
    String providerId,
    String query, {
    int limit = 25,
  }) {
    return sourceProviderSearch(
      providerId: providerId,
      query: query,
      limit: limit,
    );
  }

  Future<List<UiExternalTrack>> searchAllEnabledExternalSources(
    String query, {
    int limit = 15,
  }) async {
    final enabled = _sourceProviders.where((p) => p.enabled).toList();
    if (enabled.isEmpty || query.trim().isEmpty) return const [];
    final out = <UiExternalTrack>[];
    for (final p in enabled) {
      try {
        final rows = await sourceProviderSearch(
          providerId: p.id,
          query: query,
          limit: limit,
        );
        out.addAll(rows);
        if (out.length >= limit) break;
      } catch (_) {}
    }
    return out.take(limit).toList();
  }

  String? _loadingExternalKey;
  int _externalPlaySeq = 0;

  bool isLoadingExternalTrack(UiExternalTrack track) =>
      _loadingExternalKey == '${track.providerId}:${track.externalId}';

  Future<void> playExternalTrack(UiExternalTrack track) async {
    final key = '${track.providerId}:${track.externalId}';
    // Ignore rapid duplicate taps on the exact same track while it is resolving.
    if (_loadingExternalKey == key) return;
    final seq = ++_externalPlaySeq;
    _loadingExternalKey = key;
    notifyListeners();
    try {
      await _runPlayerCmd(
        () => sourceProviderPlay(
          providerId: track.providerId,
          externalId: track.externalId,
          title: track.title,
          artist: track.artist,
        ),
      );
    } finally {
      if (_externalPlaySeq == seq) {
        _loadingExternalKey = null;
        notifyListeners();
      }
    }
  }

  /// Resolves an external source track and adds it to the queue (or plays next).
  Future<bool> enqueueExternalTrack(
    UiExternalTrack track, {
    bool playNext = false,
  }) async {
    if (!_initialized) return false;
    final key = '${track.providerId}:${track.externalId}';
    if (_loadingExternalKey == key) return false;
    final seq = ++_externalPlaySeq;
    _loadingExternalKey = key;
    notifyListeners();
    try {
      final snap = await sourceProviderEnqueue(
        providerId: track.providerId,
        externalId: track.externalId,
        title: track.title,
        artist: track.artist,
        playNext: playNext,
      );
      _applySnapshot(snap);
      _lastError = null;
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    } finally {
      if (_externalPlaySeq == seq) {
        _loadingExternalKey = null;
        notifyListeners();
      }
    }
  }

  Future<void> playOfflineCache({
    int startIndex = 0,
    bool shuffle = false,
  }) async {
    await _runPlayerCmd(
      () => streamCachePlayAll(startIndex: startIndex, shuffle: shuffle),
    );
  }

  /// Saves the currently playing online/streamed track from the offline stream
  /// cache into the local music library. Returns the saved file path, or `null`
  /// if the stream has not finished caching yet.
  Future<String?> saveCurrentOnlineToLibrary() async {
    final current = _snapshot.current;
    if (!_initialized || current == null) return null;
    try {
      final st = await streamCacheStatus();
      final title = current.title.trim().toLowerCase();
      final artist = current.artist.trim().toLowerCase();
      UiCachedStreamEntry? match;
      for (final entry in st.entries) {
        final tOk = entry.title.trim().toLowerCase() == title;
        final aOk = artist.isEmpty ||
            entry.artist.trim().toLowerCase() == artist;
        if (tOk && aOk) {
          match = entry;
          break;
        }
      }
      if (match == null) return null;
      return await streamCacheSaveToLibrary(key: match.key);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  /// Returns `true` if the currently playing online/streamed track has already
  /// been saved to the local library from the stream cache.
  Future<bool> isCurrentOnlineSaved() async {
    final current = _snapshot.current;
    if (!_initialized || current == null) return false;
    try {
      final st = await streamCacheStatus();
      final title = current.title.trim().toLowerCase();
      final artist = current.artist.trim().toLowerCase();
      for (final entry in st.entries) {
        final tOk = entry.title.trim().toLowerCase() == title;
        final aOk = artist.isEmpty ||
            entry.artist.trim().toLowerCase() == artist;
        if (tOk && aOk && entry.savedPath != null && entry.savedPath!.isNotEmpty) {
          return true;
        }
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<int?> exportAllPlaylistsM3u(String destDir) async {
    try {
      return await libraryExportAllPlaylistsM3U(destDir: destDir);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<int?> writeAlbumTagsBatch({
    required PlatformInt64 albumId,
    String? album,
    String? albumArtist,
    String? artist,
    int? year,
    String? genre,
  }) async {
    try {
      return await albumTagsWriteBatch(
        albumId: albumId,
        album: album,
        albumArtist: albumArtist,
        artist: artist,
        year: year,
        genre: genre,
      );
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  // Cover Path & Color Cache
  String? trackCoverCached(String? path) {
    final key = path?.trim();
    if (key == null || key.isEmpty) return null;
    if (_trackCoverCache.containsKey(key)) {
      return _trackCoverCache[key];
    }
    if (_initialized && !_trackCoverLoading.contains(key)) {
      _trackCoverLoading.add(key);
      unawaited(
        libraryTrackCover(path: key).then((cover) {
          _trackCoverCache[key] = cover;
          notifyListeners();
        }).catchError((_) {
          _trackCoverCache[key] = null;
        }).whenComplete(() {
          _trackCoverLoading.remove(key);
        }),
      );
    }
    return null;
  }

  Color? coverColorCached(String? path) {
    final key = path?.trim();
    if (key == null || key.isEmpty) return null;
    if (_coverColorCache.containsKey(key)) {
      return _coverColorCache[key];
    }
    if (!_coverColorLoading.contains(key)) {
      _coverColorLoading.add(key);
      unawaited(
        coverColorForPath(path: key).then((argb) {
          _coverColorCache[key] = argb != null ? Color(argb) : null;
          notifyListeners();
        }).catchError((_) {
          _coverColorCache[key] = null;
        }).whenComplete(() {
          _coverColorLoading.remove(key);
        }),
      );
    }
    return null;
  }

  // Pinned Items
  Future<void> _refreshPinned() async {
    _pinnedItems = await pinnedList();
  }

  bool isPinned(String kind, PlatformInt64 targetId) {
    return _pinnedItems.any((p) => p.kind == kind && p.targetId == targetId);
  }

  Future<bool?> togglePinned(String kind, PlatformInt64 targetId) async {
    try {
      final pinned = await pinnedToggle(kind: kind, targetId: targetId);
      await _refreshPinned();
      notifyListeners();
      return pinned;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  UiPrefs _copyUiPrefs({
    String? language,
    bool? welcomeDismissed,
    double? sidebarWidth,
    double? rightPanelWidth,
    bool? scanOnStartup,
    bool? showFormatBadges,
  }) {
    return UiPrefs(
      language: language ?? _uiPrefs.language,
      welcomeDismissed: welcomeDismissed ?? _uiPrefs.welcomeDismissed,
      sidebarWidth: sidebarWidth ?? _uiPrefs.sidebarWidth,
      rightPanelWidth: rightPanelWidth ?? _uiPrefs.rightPanelWidth,
      scanOnStartup: scanOnStartup ?? _uiPrefs.scanOnStartup,
      showFormatBadges: showFormatBadges ?? _uiPrefs.showFormatBadges,
    );
  }

  // UI Preferences & Welcome
  void previewSidebarWidth(double width) {
    final clamped = width.clamp(176.0, 380.0);
    if ((_uiPrefs.sidebarWidth - clamped).abs() < 0.5) return;
    _uiPrefs = _copyUiPrefs(sidebarWidth: clamped);
    notifyListeners();
  }

  void previewRightPanelWidth(double width) {
    final clamped = width.clamp(270.0, 480.0);
    if ((_uiPrefs.rightPanelWidth - clamped).abs() < 0.5) return;
    _uiPrefs = _copyUiPrefs(rightPanelWidth: clamped);
    notifyListeners();
  }

  Future<void> saveUiPrefs() async {
    try {
      await uiPrefsSave(prefs: _uiPrefs);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setLanguage(String language) async {
    final normalized = language.trim();
    if (_uiPrefs.language == normalized) return;
    _uiPrefs = _copyUiPrefs(language: normalized);
    AppStrings.setLanguage(normalized);
    notifyListeners();
    await saveUiPrefs();
  }

  Future<void> setScanOnStartup(bool enabled) async {
    if (_uiPrefs.scanOnStartup == enabled) return;
    _uiPrefs = _copyUiPrefs(scanOnStartup: enabled);
    notifyListeners();
    await saveUiPrefs();
  }

  Future<void> setShowFormatBadges(bool enabled) async {
    if (_uiPrefs.showFormatBadges == enabled) return;
    _uiPrefs = _copyUiPrefs(showFormatBadges: enabled);
    notifyListeners();
    await saveUiPrefs();
  }

  Future<void> _loadCloseToTray() async {
    try {
      _closeToTray = await appGetCloseToTray();
      await DesktopTrayBridge.setCloseToTray(_closeToTray);
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setCloseToTray(bool enabled) async {
    if (_closeToTray == enabled) return;
    _closeToTray = enabled;
    notifyListeners();
    try {
      await appSetCloseToTray(enabled: enabled);
      await DesktopTrayBridge.setCloseToTray(enabled);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> _loadAutoProcessDownloads() async {
    try {
      _autoProcessDownloads = await appGetAutoProcessDownloads();
      _autoOrganizeDownloads = await appGetAutoOrganizeDownloads();
      _acoustidApiKey = await appGetAcoustidApiKey();
      final creds = await appGetPodcastIndexCredentials();
      _podcastIndexKey = creds.key;
      _podcastIndexHasSecret = creds.hasSecret;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setAutoProcessDownloads(bool enabled) async {
    if (_autoProcessDownloads == enabled) return;
    _autoProcessDownloads = enabled;
    notifyListeners();
    try {
      await appSetAutoProcessDownloads(enabled: enabled);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setAutoOrganizeDownloads(bool enabled) async {
    if (_autoOrganizeDownloads == enabled) return;
    _autoOrganizeDownloads = enabled;
    notifyListeners();
    try {
      await appSetAutoOrganizeDownloads(enabled: enabled);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> setAcoustidApiKey(String key) async {
    final trimmed = key.trim();
    if (_acoustidApiKey == trimmed) return;
    _acoustidApiKey = trimmed;
    notifyListeners();
    try {
      _acoustidApiKey = await appSetAcoustidApiKey(key: trimmed);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<bool> setPodcastIndexCredentials(String key, String secret) async {
    try {
      final creds = await appSetPodcastIndexCredentials(
        key: key.trim(),
        secret: secret.trim(),
      );
      _podcastIndexKey = creds.key;
      _podcastIndexHasSecret = creds.hasSecret;
      _lastError = null;
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<List<UiPodcastChapter>?> fetchPodcastChapters(int episodeId) async {
    try {
      return await podcastEpisodeChapters(episodeId: episodeId);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastTranscript?> fetchPodcastTranscript(
    int episodeId,
    int index,
  ) async {
    try {
      return await podcastEpisodeTranscript(
        episodeId: episodeId,
        index: index,
      );
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<String?> fetchPodcastImage(String url) async {
    try {
      return await podcastRemoteImage(url: url);
    } catch (_) {
      return null;
    }
  }

  Future<void> setPodcastEpisodeEnclosure(
    int episodeId,
    String? enclosureUrl,
  ) async {
    try {
      await podcastSetEpisodeEnclosure(
        episodeId: episodeId,
        enclosureUrl: enclosureUrl,
      );
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> dismissWelcome() async {
    if (_uiPrefs.welcomeDismissed) return;
    _uiPrefs = _copyUiPrefs(welcomeDismissed: true);
    notifyListeners();
    await saveUiPrefs();
  }

  /// Moves a track inside the active playback queue (`from` -> `to`).
  Future<void> moveQueueEntry(int from, int to) async {
    if (from == to || from < 0 || to < 0) return;
    try {
      final snap = await playerMoveQueueEntry(from: from, to: to);
      _applySnapshot(snap);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  /// Returns true if [path] points to a user-chosen `custom_` cover/portrait.
  static bool isCustomCoverPath(String? path) {
    if (path == null || path.isEmpty) return false;
    final normalized = path.replaceAll('\\', '/');
    final fileName = normalized.split('/').last;
    return fileName.startsWith('custom_');
  }

  Future<UiAlbumRow?> setAlbumCoverFile(
    PlatformInt64 albumId,
    String imagePath,
  ) async {
    try {
      final row = await librarySetAlbumCoverFile(
        albumId: albumId,
        imagePath: imagePath,
      );
      _trackCoverCache.clear();
      await _onLibraryChanged();
      return row;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiAlbumRow?> clearAlbumCover(PlatformInt64 albumId) async {
    try {
      final row = await libraryClearAlbumCover(albumId: albumId);
      _trackCoverCache.clear();
      await _onLibraryChanged();
      return row;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<String?> setArtistImageFile(
    String artistName,
    String imagePath,
  ) async {
    try {
      final saved = await librarySetArtistImageFile(
        artistName: artistName,
        imagePath: imagePath,
      );
      await _onLibraryChanged();
      return saved;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<bool> clearArtistImage(String artistName) async {
    try {
      await libraryClearArtistImage(artistName: artistName);
      await _onLibraryChanged();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<String?> fetchDefaultMusicDir() {
    return defaultMusicDir();
  }

  // Lyrics save
  Future<String> saveCurrentLyricsLrc(String trackPath, String content) async {
    final savedPath = await lyricsSaveLrc(
      trackPath: trackPath,
      content: content,
    );
    await refreshLyrics();
    return savedPath;
  }

  // Tag Editor & MusicBrainz Metadata Matching
  Future<UiTrackTags> readTrackTags(String path) {
    return trackTagsRead(path: path);
  }

  Future<void> writeTrackTags(String path, UiTrackTags newTags) async {
    await trackTagsWrite(path: path, newTags: newTags);
    await _onLibraryChanged();
  }

  Future<List<UiAlbumMatchCandidate>> matchAlbumMetadata(
    PlatformInt64 albumId,
  ) {
    return metadataMatchAlbum(albumId: albumId);
  }

  Future<UiMetadataApplyResult> applyAlbumMetadata({
    required PlatformInt64 albumId,
    required String releaseMbid,
    required bool downloadCover,
  }) async {
    final result = await metadataApplyAlbum(
      albumId: albumId,
      releaseMbid: releaseMbid,
      downloadCover: downloadCover,
    );
    await _onLibraryChanged();
    return result;
  }

  Future<int> undoLastMetadata() async {
    final count = await metadataUndoLast();
    await _onLibraryChanged();
    return count;
  }

  Future<bool> canUndoMetadata() {
    return metadataCanUndo();
  }

  Future<List<UiTrackMatchCandidate>> matchTrackMetadata(
    PlatformInt64 trackId,
  ) {
    if (!_initialized) return Future.value(const []);
    return metadataMatchTrack(trackId: trackId);
  }

  Future<List<UiTrackMatchCandidate>> identifyTrackByAudio(
    PlatformInt64 trackId,
  ) {
    if (!_initialized) return Future.value(const []);
    return metadataIdentifyTrackByAudio(trackId: trackId);
  }

  Future<int> applyTrackMetadata(
    PlatformInt64 trackId,
    String candidateId,
  ) async {
    if (!_initialized) return 0;
    final updated = await metadataApplyTrack(
      trackId: trackId,
      candidateId: candidateId,
    );
    await _onLibraryChanged();
    return updated;
  }

  // Artist Enrichment
  Future<UiArtistDetail?> enrichArtist(String name) async {
    if (!_initialized) return null;
    try {
      final res = await artistEnrich(name: name);
      if (res != null) {
        _evictArtworkCaches();
        unawaited(_refreshArtists());
        unawaited(_refreshHome());
        notifyListeners();
      }
      return res;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> enrichAllArtists() async {
    if (!_initialized) return;
    try {
      _artistScanProgress = await artistEnrichAll();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshArtistEnrichStatus() async {
    if (!_initialized) return;
    try {
      _artistScanProgress = await artistEnrichStatus();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> cancelArtistEnrich() async {
    if (!_initialized) return;
    try {
      await artistEnrichCancel();
      _artistScanProgress = await artistEnrichStatus();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> startMetadataEnrich() async {
    if (!_initialized) return;
    try {
      metadataEnrichNotifier.value = await metadataEnrichStart();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshMetadataEnrichStatus() async {
    if (!_initialized) return;
    try {
      metadataEnrichNotifier.value = await metadataEnrichStatus();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> cancelMetadataEnrich() async {
    if (!_initialized) return;
    try {
      await metadataEnrichCancel();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  // Online Search, Playback, Tools & Downloads
  Future<void> _runOnlineStatusCmd(Future<UiOnlineStatus> Function() fn) async {
    if (!_initialized) return;
    try {
      _onlineStatus = await fn();
    } catch (e) {
      _lastError = e.toString();
    } finally {
      notifyListeners();
    }
  }

  Future<void> refreshOnlineStatus() =>
      _runOnlineStatusCmd(() => rust_api.onlineStatus());

  Future<void> setOnlineDownloadDir(String dir) =>
      _runOnlineStatusCmd(() => onlineSetDownloadDir(dir: dir));

  Future<void> setOnlineYtdlpPath(String? path) =>
      _runOnlineStatusCmd(() => onlineSetYtdlpPath(path: path));

  /// Scans `PATH` (read-only) for pre-installed `yt-dlp` / `ffmpeg`.
  void refreshDetectedSystemTools({
    DetectedSystemTools Function()? detector,
    bool notify = true,
  }) {
    _detectedSystemTools = (detector ?? detectSystemToolsOnPath)();
    _systemToolsChecked = true;
    if (notify) {
      notifyListeners();
    }
  }

  /// Attaches user-approved system tools without downloading anything.
  Future<void> attachDetectedSystemTools([
    DetectedSystemTools? overrideTools,
  ]) async {
    final tools = overrideTools ?? _detectedSystemTools;
    if (tools.ytdlpPath != null &&
        _onlineStatus?.ytdlpPath?.isNotEmpty != true) {
      await setOnlineYtdlpPath(tools.ytdlpPath);
    }
    _systemToolsAttached = true;
    notifyListeners();
  }

  /// Dismisses the opt-in system tool suggestion card.
  void dismissDetectedSystemTools() {
    _systemToolsDismissed = true;
    notifyListeners();
  }

  Future<UiOnlineSearchResult> searchOnline(String query) {
    if (!_initialized) {
      return Future.value(
        const UiOnlineSearchResult(artists: [], albums: [], tracks: []),
      );
    }
    return onlineSearch(query: query);
  }

  Future<List<String>> fetchOnlineSuggestions(String query) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) {
      return const [];
    }
    final qLow = trimmed.toLowerCase();
    final out = <String>[];
    final seen = <String>{qLow};

    for (final item in SearchHistoryStore.items.value) {
      final t = item.trim();
      final low = t.toLowerCase();
      if (t.isNotEmpty && low.contains(qLow) && seen.add(low)) {
        out.add(t);
        if (out.length >= 6) return out;
      }
    }

    if (!_initialized) {
      return out;
    }

    final rustItems = await onlineSearchSuggestions(
      query: trimmed,
    ).catchError((_) => const <String>[]);
    for (final item in rustItems) {
      final t = item.trim();
      final low = t.toLowerCase();
      if (t.isNotEmpty && seen.add(low)) {
        out.add(t);
        if (out.length >= 6) break;
      }
    }
    return out;
  }

  Future<UiOnlineAlbumDetail> fetchOnlineAlbumDetail(UiOnlineAlbum album) {
    if (!_initialized) {
      return Future.value(UiOnlineAlbumDetail(album: album, tracks: const []));
    }
    return onlineAlbumDetail(album: album);
  }

  Future<void> playOnlineTracks(
    List<UiOnlineTrack> tracks, {
    int startIndex = 0,
  }) async {
    if (!_initialized || tracks.isEmpty) return;
    await _runPlayerCmd(
      () => onlinePlayTracks(tracks: tracks, startIndex: startIndex),
    );
  }

  /// Resolves an online track and adds it to the queue (or plays next).
  Future<bool> enqueueOnlineTrack(
    UiOnlineTrack track, {
    bool playNext = false,
  }) async {
    if (!_initialized) return false;
    try {
      final snap = await onlineEnqueueTrack(
        track: track,
        playNext: playNext,
      );
      _applySnapshot(snap);
      _lastError = null;
      notifyListeners();
      return true;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<UiDownloadJob?> downloadOnlineTrack(UiOnlineTrack track) async {
    if (!_initialized) return null;
    try {
      final job = await onlineDownloadTrack(track: track);
      _downloads = await onlineDownloads();
      notifyListeners();
      return job;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiDownloadJob?> downloadOnlineAlbum(
    UiOnlineAlbum album,
    List<UiOnlineTrack> tracks,
  ) async {
    if (!_initialized) return null;
    try {
      final job = await onlineDownloadAlbum(album: album, tracks: tracks);
      _downloads = await onlineDownloads();
      notifyListeners();
      return job;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> _runDownloadsCmd(
    Future<List<UiDownloadJob>> Function() fn,
  ) async {
    if (!_initialized) return;
    try {
      _downloads = await fn();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> _onDownloadsChanged() async {
    if (!_initialized) return;
    if (_downloadsThrottleTimer != null) {
      _downloadsRefreshPending = true;
      return;
    }
    await _flushDownloadsRefresh();
    _downloadsThrottleTimer = Timer(const Duration(milliseconds: 250), () {
      _downloadsThrottleTimer = null;
      if (_downloadsRefreshPending) {
        _downloadsRefreshPending = false;
        unawaited(_onDownloadsChanged());
      }
    });
  }

  Future<void> _flushDownloadsRefresh() async {
    if (!_initialized) return;
    try {
      _downloads = await onlineDownloads();
      _tagReviews = await metadataTagReviewQueue();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshDownloads() async {
    if (!_initialized) return;
    await _runDownloadsCmd(onlineDownloads);
    try {
      _tagReviews = await metadataTagReviewQueue();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> refreshTagReviews() async {
    if (!_initialized) return;
    try {
      _tagReviews = await metadataTagReviewQueue();
      notifyListeners();
    } catch (_) {}
  }

  Future<void> dismissTagReview(int trackId) async {
    if (!_initialized) return;
    try {
      await metadataTagReviewDismiss(trackId: trackId);
      _tagReviews = _tagReviews
          .where((r) => r.trackId != trackId)
          .toList(growable: false);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> cancelDownload(BigInt id) =>
      _runDownloadsCmd(() => onlineCancelDownload(id: id));

  Future<void> clearFinishedDownloads() =>
      _runDownloadsCmd(onlineClearFinished);

  // Network & Privacy Settings
  void _applyNetSettings(UiNetSettings settings) {
    _netSettings = settings;
    _offlineMode = settings.offlineMode;
  }

  Future<void> _runNetSettingsCmd(Future<UiNetSettings> Function() fn) async {
    if (!_initialized) return;
    try {
      final settings = await fn();
      _applyNetSettings(settings);
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshNetSettings() => _runNetSettingsCmd(appGetNetSettings);

  Future<void> setNetFeature(String feature, bool enabled) =>
      _runNetSettingsCmd(
        () => appSetNetFeature(feature: feature, enabled: enabled),
      );

  Future<void> setLyricsSaveMode(String mode) =>
      _runNetSettingsCmd(() => appSetLyricsSave(mode: mode));


  // Podcasts (Phase 1 & 2)
  Future<List<UiPodcastDirectoryShow>?> searchPodcastsDirectory(
    String term, {
    int limit = 25,
  }) async {
    try {
      final rows = await podcastSearchDirectory(term: term, limit: limit);
      notifyListeners();
      return rows;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastFeed?> subscribePodcast(String input) async {
    try {
      final feed = await podcastSubscribe(input: input);
      _libraryRevision++;
      await _refreshPodcasts();
      notifyListeners();
      return feed;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<List<UiPodcastFeed>?> fetchPodcastSubscriptions() async {
    try {
      return await podcastSubscriptions();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastFeed?> fetchPodcastFeed(int feedId) async {
    try {
      return await podcastFeed(feedId: feedId);
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastEpisodePage?> fetchPodcastEpisodesPage({
    required int feedId,
    required int offset,
    required int limit,
    String filter = 'all',
    String? query,
  }) async {
    try {
      return await podcastEpisodesPage(
        feedId: feedId,
        offset: offset,
        limit: limit,
        filter: filter,
        query: query,
      );
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastEpisodePage?> fetchPodcastLatestEpisodes({
    required int offset,
    required int limit,
    String filter = 'all',
    String? query,
  }) async {
    try {
      return await podcastLatestEpisodes(
        offset: offset,
        limit: limit,
        filter: filter,
        query: query,
      );
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastRefreshSummary?> refreshPodcastFeed(int feedId) async {
    try {
      final summary = await podcastRefreshFeed(feedId: feedId);
      _libraryRevision++;
      notifyListeners();
      return summary;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<List<UiPodcastRefreshSummary>?> refreshAllPodcasts() async {
    try {
      final results = await podcastRefreshAll();
      _libraryRevision++;
      notifyListeners();
      return results;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<bool> removePodcastSubscription(int feedId) async {
    try {
      final removed = await podcastRemoveSubscription(feedId: feedId);
      _libraryRevision++;
      unawaited(_refreshPodcasts());
      notifyListeners();
      return removed;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<void> setPodcastAutoDownload(int feedId, bool enabled) async {
    try {
      await podcastSetAutoDownload(feedId: feedId, enabled: enabled);
      _libraryRevision++;
      unawaited(_refreshPodcasts());
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<UiPodcastOpmlSummary?> importPodcastOpml(List<int> bytes) async {
    try {
      final summary = await podcastImportOpml(bytes: bytes);
      _libraryRevision++;
      notifyListeners();
      return summary;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<String?> exportPodcastOpml() async {
    try {
      return await podcastExportOpml();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<void> playPodcastEpisode(int episodeId) async {
    await _runPlayerCmd(() => podcastPlayEpisode(episodeId: episodeId));
  }

  Future<void> enqueuePodcastEpisode(
    int episodeId, {
    bool playNext = false,
  }) async {
    await _runPlayerCmd(
      () => podcastEnqueueEpisode(episodeId: episodeId, playNext: playNext),
    );
  }

  Future<void> setPodcastEpisodeCompleted(
    int episodeId,
    bool completed,
  ) async {
    try {
      await podcastSetEpisodeCompleted(
        episodeId: episodeId,
        completed: completed,
      );
      _libraryRevision++;
      unawaited(_refreshPodcasts());
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> downloadPodcastEpisode(int episodeId) async {
    try {
      await podcastDownloadEpisode(episodeId: episodeId);
      _libraryRevision++;
      unawaited(_refreshPodcasts());
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> cancelPodcastDownload(int episodeId) async {
    try {
      await podcastCancelDownload(episodeId: episodeId);
      _libraryRevision++;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
  }

  Future<bool> deletePodcastDownload(int episodeId) async {
    try {
      final deleted = await podcastDeleteDownload(episodeId: episodeId);
      _libraryRevision++;
      unawaited(_refreshPodcasts());
      notifyListeners();
      return deleted;
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<List<UiPodcastEpisode>?> fetchPodcastDownloads() async {
    try {
      return await podcastDownloads();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  Future<UiPodcastStorageInfo?> fetchPodcastStorageInfo() async {
    try {
      return await podcastStorageInfo();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
      return null;
    }
  }

  // Updates
  Future<void> _checkForUpdateQuietly() async {
    if (!_initialized || _offlineMode) return;
    try {
      final info = await appCheckUpdate();
      _updateInfo = info;
      if (info.updateAvailable) {
        _updateBannerDismissed = false;
      }
      notifyListeners();
    } catch (_) {
      // Quiet startup check: ignore offline/disabled/network errors.
    }
  }

  Future<UiUpdateInfo?> checkForUpdate() async {
    if (!_initialized) return null;
    _checkingUpdate = true;
    _updateError = null;
    _updateNotice = null;
    notifyListeners();
    try {
      final info = await appCheckUpdate();
      _updateInfo = info;
      if (info.updateAvailable) {
        _updateBannerDismissed = false;
      }
      return info;
    } catch (e) {
      _updateError = e.toString();
      _lastError = e.toString();
      return null;
    } finally {
      _checkingUpdate = false;
      notifyListeners();
    }
  }

  Future<void> downloadAndInstallUpdate() async {
    if (!_initialized || _downloadingUpdate) return;
    _downloadingUpdate = true;
    _updateError = null;
    _updateNotice = null;
    notifyListeners();
    try {
      String path;
      UiUpdateDownload? dl;
      final cached = _downloadedUpdatePath;
      if (cached != null && await File(cached).exists()) {
        path = cached;
      } else {
        _updateDownloadReceived = 0;
        _updateDownloadTotal = null;
        notifyListeners();
        final basePath = await AndroidPlatformBridge.getInstalledApkPath();
        dl = await appDownloadUpdate(basePackagePath: basePath);
        path = dl.path;
        _downloadedUpdatePath = path;
      }

      final deltaPrefix = dl != null && dl.usedDelta
          ? 'Delta patch applied (${(dl.downloadedBytes.toDouble() / (1024 * 1024)).toStringAsFixed(1)} MB downloaded). '
          : '';

      final outcome = await UpdateInstaller.install(path);
      switch (outcome) {
        case UpdateInstallOutcome.restarting:
          _updateNotice = '${deltaPrefix}Installing update and restarting...';
        case UpdateInstallOutcome.launched:
          _updateNotice =
              '${deltaPrefix}Installer opened. Follow the prompt to finish updating.';
        case UpdateInstallOutcome.permissionRequired:
          _updateNotice =
              'Allow "Install unknown apps" for NeoModern, then tap Install again.';
        case UpdateInstallOutcome.unsupported:
          _updateError =
              'In-app installation is not available on this platform.';
      }
    } catch (e) {
      _updateError = e.toString();
    } finally {
      _downloadingUpdate = false;
      notifyListeners();
    }
  }

  void dismissUpdateBanner() {
    if (_updateBannerDismissed) return;
    _updateBannerDismissed = true;
    notifyListeners();
  }

  Future<void> openUpdateReleasePage() async {
    final url = _updateInfo?.url;
    if (url == null || url.isEmpty) return;
    await UpdateInstaller.openReleaseUrl(url);
  }

  Future<void> openFlathubPage() async {
    await UpdateInstaller.openFlathubPage();
  }

  @visibleForTesting
  void setUpdateStateForTest({
    UiUpdateInfo? info,
    bool downloading = false,
    int received = 0,
    int? total,
    String? downloadedPath,
    String? error,
    String? notice,
    bool dismissed = false,
  }) {
    _updateInfo = info;
    _downloadingUpdate = downloading;
    _updateDownloadReceived = received;
    _updateDownloadTotal = total;
    _downloadedUpdatePath = downloadedPath;
    _updateError = error;
    _updateNotice = notice;
    _updateBannerDismissed = dismissed;
    notifyListeners();
  }

  // Backup, Restore & Folder Relocation
  Future<void> _refreshAutoBackupQuietly() async {
    try {
      _autoBackupStatus = await rust_api.backupAutoStatus();
      notifyListeners();
    } catch (_) {}
  }

  Future<UiBackupExportResult> backupExport(String destPath) {
    return rust_api.backupExport(destPath: destPath);
  }

  Future<UiBackupPreview> backupInspect(String srcPath) {
    return rust_api.backupInspect(srcPath: srcPath);
  }

  Future<UiBackupImportResult> backupStageImport(String srcPath) {
    return rust_api.backupStageImport(srcPath: srcPath);
  }

  Future<UiAutoBackupStatus> backupAutoStatus() async {
    final status = await rust_api.backupAutoStatus();
    _autoBackupStatus = status;
    notifyListeners();
    return status;
  }

  Future<UiAutoBackupStatus> backupSetAuto({
    required bool enabled,
    String? folder,
    required String cadence,
    required int keep,
  }) async {
    final status = await rust_api.backupSetAuto(
      enabled: enabled,
      folder: folder,
      cadence: cadence,
      keep: keep,
    );
    _autoBackupStatus = status;
    notifyListeners();
    return status;
  }

  Future<UiAutoBackupStatus> backupRunAutoNow() async {
    final status = await rust_api.backupRunAutoNow();
    _autoBackupStatus = status;
    notifyListeners();
    return status;
  }

  Future<UiRelocatePreview> folderRelocatePreview(
    int folderId,
    String newPath,
  ) {
    return rust_api.folderRelocatePreview(
      folderId: PlatformInt64Util.from(folderId),
      newPath: newPath,
    );
  }

  Future<UiRelocateResult> folderRelocateApply(
    int folderId,
    String newPath,
  ) async {
    final result = await rust_api.folderRelocateApply(
      folderId: PlatformInt64Util.from(folderId),
      newPath: newPath,
    );
    await _onLibraryChanged();
    return result;
  }

  Future<List<UiFolderInfo>> libraryMissingFolders() async {
    final missing = await rust_api.libraryMissingFolders();
    _missingFolders = missing;
    notifyListeners();
    return missing;
  }

  bool? _lastNotifShuffle;
  bool? _lastNotifFavorite;

  @override
  void notifyListeners() {
    if (Platform.isAndroid && _initialized) {
      final shuffle = _snapshot.shuffle;
      final fav = isCurrentFavorite;
      if (shuffle != _lastNotifShuffle || fav != _lastNotifFavorite) {
        _lastNotifShuffle = shuffle;
        _lastNotifFavorite = fav;
        unawaited(
          AndroidAudioBridge.instance.updateNotificationState(
            shuffle: shuffle,
            isFavorite: fav,
          ),
        );
      }
    }
    super.notifyListeners();
  }

  @override
  void dispose() {
    if (Platform.isAndroid) {
      AndroidAudioBridge.instance.onToggleShuffle = null;
      AndroidAudioBridge.instance.onToggleFavorite = null;
    }
    _stopInterpTimer();
    _scanNotifyTimer?.cancel();
    _downloadsThrottleTimer?.cancel();
    _eventSub?.cancel();
    positionNotifier.dispose();
    metadataEnrichNotifier.dispose();
    super.dispose();
  }
}
