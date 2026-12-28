import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/mobile/mobile_sheet.dart';
import 'package:neomodern/ui/widgets/online_search_helpers.dart';

String formatPodcastDate(PlatformInt64? seconds, {bool short = false}) {
  if (seconds == null || seconds <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(seconds.toInt() * 1000);
  final day = d.day.toString().padLeft(2, '0');
  final month = d.month.toString().padLeft(2, '0');
  if (short) return '$day.$month.${d.year % 100}';
  return '$day.$month.${d.year}';
}

String formatPodcastDuration(PlatformInt64? ms) {
  if (ms == null || ms <= 0) return '';
  final total = ms.toInt() ~/ 1000;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

String formatPodcastBytes(int bytes) {
  final value = bytes.toDouble();
  if (value < 1024) return '${bytes}B';
  if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
  if (value < 1024 * 1024 * 1024) {
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(value / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

bool _looksLikePodcastInput(String raw) {
  final value = raw.trim().toLowerCase();
  return value.startsWith('http://') ||
      value.startsWith('https://') ||
      value.contains('podcasts.apple.com');
}

class PodcastsView extends StatefulWidget {
  const PodcastsView({
    super.key,
    required this.controller,
    this.embeddedMobile = false,
    this.initialFeedId,
    this.externalFeedId,
    this.externalNonce = 0,
    this.onClose,
  });

  final PlayerController controller;
  final bool embeddedMobile;
  final PlatformInt64? initialFeedId;
  final PlatformInt64? externalFeedId;
  final int externalNonce;
  final VoidCallback? onClose;

  @override
  State<PodcastsView> createState() => _PodcastsViewState();
}

class _PodcastsViewState extends State<PodcastsView> {
  final TextEditingController _searchCtrl = TextEditingController();
  int _section = 0; // 0 shows, 1 latest, 2 in progress, 3 downloads
  bool _loading = true;
  bool _busy = false;
  bool _searchingDirectory = false;
  List<UiPodcastDirectoryShow> _directory = const [];
  bool _directoryActive = false;
  final Set<int> _subscribing = {};
  List<UiPodcastFeed> _shows = const [];
  List<UiPodcastEpisode> _downloads = const [];
  UiPodcastStorageInfo? _storage;
  int _refreshNonce = 0;
  int _seenRevision = -1;
  PlatformInt64? _selectedFeedId;
  UiPodcastFeed? _selectedFeed;

  PlayerController get ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _seenRevision = ctrl.libraryRevision;
    ctrl.addListener(_onControllerChanged);
    if (widget.initialFeedId != null) {
      _selectedFeedId = widget.initialFeedId;
      unawaited(_loadSelectedFeed(widget.initialFeedId!));
    }
    if (widget.externalFeedId != null) {
      _selectedFeedId = widget.externalFeedId;
      unawaited(_loadSelectedFeed(widget.externalFeedId!));
    }
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(covariant PodcastsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      _seenRevision = widget.controller.libraryRevision;
      widget.controller.addListener(_onControllerChanged);
    }
    if (widget.externalFeedId != null &&
        (oldWidget.externalNonce != widget.externalNonce ||
            oldWidget.externalFeedId != widget.externalFeedId)) {
      _selectedFeedId = widget.externalFeedId;
      unawaited(_loadSelectedFeed(widget.externalFeedId!));
      setState(() {});
    }
  }

  Future<void> _loadSelectedFeed(PlatformInt64 feedId) async {
    final feed = await ctrl.fetchPodcastFeed(feedId);
    if (!mounted || _selectedFeedId != feedId) return;
    if (feed != null) {
      setState(() => _selectedFeed = feed);
    }
  }

  @override
  void dispose() {
    ctrl.removeListener(_onControllerChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (ctrl.libraryRevision != _seenRevision) {
      _seenRevision = ctrl.libraryRevision;
      unawaited(_reload(light: true));
    }
  }

  Future<void> _reload({bool light = false}) async {
    final shows = await ctrl.fetchPodcastSubscriptions();
    final downloads = await ctrl.fetchPodcastDownloads();
    final storage = await ctrl.fetchPodcastStorageInfo();
    if (!mounted) return;
    setState(() {
      if (shows != null) _shows = shows;
      if (downloads != null) _downloads = downloads;
      if (storage != null) _storage = storage;
      _loading = false;
      _refreshNonce++;
      if (_selectedFeedId != null && shows != null) {
        final match = shows.where((s) => s.id == _selectedFeedId);
        if (match.isNotEmpty) _selectedFeed = match.first;
      }
    });
    if (!light && _selectedFeedId != null) {
      final feed = await ctrl.fetchPodcastFeed(_selectedFeedId!);
      if (mounted && feed != null && feed.id == _selectedFeedId) {
        setState(() => _selectedFeed = feed);
      }
    }
  }

  Future<void> _handleSearch() async {
    final raw = _searchCtrl.text.trim();
    if (raw.isEmpty || _busy) return;
    if (_looksLikePodcastInput(raw)) {
      await _subscribeFeed(raw);
      return;
    }
    setState(() {
      _searchingDirectory = true;
      _directoryActive = true;
      _directory = const [];
    });
    final results = await ctrl.searchPodcastsDirectory(raw);
    if (!mounted) return;
    setState(() {
      _searchingDirectory = false;
      _directory = results ?? const [];
    });
    if (results != null && results.isEmpty) {
      _showSnack(t('No podcasts found.'));
    }
  }

  Future<void> _subscribeFeed(String input) async {
    if (_busy) return;
    setState(() => _busy = true);
    final feed = await ctrl.subscribePodcast(input);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (feed != null) {
        _searchCtrl.clear();
        _directoryActive = false;
        _directory = const [];
      }
    });
    if (feed != null) {
      _showSnack(t('Subscribed to {title}', {'title': feed.title}));
      await _reload();
    }
  }

  Future<void> _subscribeDirectoryShow(UiPodcastDirectoryShow show) async {
    final feedUrl = show.feedUrl;
    if (feedUrl == null || _subscribing.contains(show.hashCode)) return;
    setState(() => _subscribing.add(show.hashCode));
    final feed = await ctrl.subscribePodcast(feedUrl);
    if (!mounted) return;
    setState(() => _subscribing.remove(show.hashCode));
    if (feed != null) {
      _showSnack(t('Subscribed to {title}', {'title': feed.title}));
      await _reload();
    }
  }

  Future<void> _refreshAll() async {
    if (_busy) return;
    setState(() => _busy = true);
    final results = await ctrl.refreshAllPodcasts();
    if (!mounted) return;
    setState(() => _busy = false);
    if (results == null) return;
    final failed = results.where((r) => r.error != null).length;
    final added = results.fold<int>(0, (sum, r) => sum + r.addedEpisodes);
    _showSnack(
      failed > 0
          ? t(
              'Refreshed {count} show(s), {added} new episode(s), {failed} failed',
              {'count': results.length, 'added': added, 'failed': failed},
            )
          : t('Refreshed {count} show(s), {added} new episode(s)', {
              'count': results.length,
              'added': added,
            }),
    );
    await _reload();
  }

  Future<void> _importOpml() async {
    if (_busy) return;
    try {
      final isAndroid = Platform.isAndroid;
      final files = await FilePicker.pickFiles(
        dialogTitle: t('Import OPML'),
        type: isAndroid ? FileType.any : FileType.custom,
        allowedExtensions: isAndroid ? null : const ['opml', 'xml'],
      );
      if (!mounted || files.isEmpty) return;
      final file = files.first;
      final path = file.path;
      final Uint8List bytes =
          (path != null && path.isNotEmpty && File(path).existsSync())
          ? await File(path).readAsBytes()
          : await file.readAsBytes();
      if (bytes.isEmpty) return;
      setState(() => _busy = true);
      final summary = await ctrl.importPodcastOpml(bytes);
      if (!mounted) return;
      setState(() => _busy = false);
      if (summary != null) {
        _showSnack(
          t(
            'Imported {subscribed} subscribed, {already} already subscribed, {failed} failed',
            {
              'subscribed': summary.subscribed,
              'already': summary.alreadySubscribed,
              'failed': summary.failed,
            },
          ),
        );
        await _reload();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _showSnack(t('Could not import OPML: {error}', {'error': '$e'}));
    }
  }

  Future<void> _exportOpml() async {
    final opml = await ctrl.exportPodcastOpml();
    if (!mounted || opml == null) return;
    try {
      final bytes = Uint8List.fromList(utf8.encode(opml));
      if (Platform.isAndroid) {
        await FilePicker.saveFile(
          dialogTitle: t('Export OPML'),
          fileName: 'neomodern-podcasts.opml',
          bytes: bytes,
        );
      } else {
        final uri = await FilePicker.saveFile(
          dialogTitle: t('Export OPML'),
          fileName: 'neomodern-podcasts.opml',
          bytes: Uint8List(0),
        );
        if (uri == null) return;
        final path = uri.isScheme('file') ? uri.toFilePath() : uri.toString();
        if (path.isEmpty) return;
        await File(path).writeAsString(opml);
      }
      if (mounted) _showSnack(t('Podcasts exported'));
    } catch (e) {
      if (mounted) {
        _showSnack(t('Could not export OPML: {error}', {'error': '$e'}));
      }
    }
  }

  Future<void> _showPodcastIndexDialog() async {
    final keyCtrl = TextEditingController(text: ctrl.podcastIndexKey);
    final secretCtrl = TextEditingController();
    String? error;
    var busy = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.zinc900,
          title: Text(
            t('Podcast Index API'),
            style: const TextStyle(fontSize: 16, color: AppTheme.zinc100),
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  t(
                    'Optional: enter your own Podcast Index API key and secret. They are stored locally and only sent to api.podcastindex.org. Clearing the key removes both.',
                  ),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.zinc400,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: keyCtrl,
                  enabled: !busy,
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    labelText: t('API key'),
                    hintText: t('Paste your Podcast Index API key'),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: secretCtrl,
                  enabled: !busy,
                  obscureText: true,
                  style: const TextStyle(fontSize: 13.5),
                  decoration: InputDecoration(
                    labelText: t('API secret'),
                    hintText: ctrl.podcastIndexHasSecret
                        ? t('Saved — leave blank to keep')
                        : t('Paste your Podcast Index API secret'),
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    error!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.danger,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (ctrl.podcastIndexKey.isNotEmpty || ctrl.podcastIndexHasSecret)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        setDialogState(() {
                          busy = true;
                          error = null;
                        });
                        final ok = await ctrl.setPodcastIndexCredentials(
                          '',
                          '',
                        );
                        if (!dialogContext.mounted) return;
                        if (ok) {
                          Navigator.of(dialogContext).pop(true);
                        } else {
                          setDialogState(() {
                            busy = false;
                            error = ctrl.lastError;
                          });
                        }
                      },
                child: Text(t('Clear')),
              ),
            TextButton(
              onPressed: busy ? null : () => Navigator.of(dialogContext).pop(),
              child: Text(t('Cancel')),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      final ok = await ctrl.setPodcastIndexCredentials(
                        keyCtrl.text,
                        secretCtrl.text,
                      );
                      if (!dialogContext.mounted) return;
                      if (ok) {
                        Navigator.of(dialogContext).pop(true);
                      } else {
                        setDialogState(() {
                          busy = false;
                          error =
                              ctrl.lastError ?? t('Could not save credentials');
                        });
                      }
                    },
              child: Text(t('Save')),
            ),
          ],
        ),
      ),
    );
    keyCtrl.dispose();
    secretCtrl.dispose();
    if (saved == true && mounted) {
      _showSnack(t('Podcast Index API credentials saved'));
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  void _openShow(UiPodcastFeed feed) {
    if (widget.embeddedMobile) {
      final feedId = feed.id;
      unawaited(
        Navigator.of(context).push<void>(
          MobileSheetRoute<void>(
            builder: (_) => Scaffold(
              backgroundColor: AppTheme.zinc950,
              body: SafeArea(
                child: PodcastsView(
                  controller: ctrl,
                  embeddedMobile: true,
                  initialFeedId: feedId,
                ),
              ),
            ),
          ),
        ),
      );
      return;
    }
    setState(() {
      _selectedFeedId = feed.id;
      _selectedFeed = feed;
    });
  }

  void _closeShow() {
    setState(() {
      _selectedFeedId = null;
      _selectedFeed = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final hPad = widget.embeddedMobile ? 16.0 : 24.0;
    if (_selectedFeedId != null) {
      return _PodcastShowDetail(
        controller: ctrl,
        feedId: _selectedFeedId!,
        initialFeed: _selectedFeed,
        onBack: () {
          if (widget.initialFeedId != null && Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          } else {
            _closeShow();
          }
        },
        embeddedMobile: widget.embeddedMobile,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            hPad,
            widget.embeddedMobile ? 6 : 20,
            hPad,
            8,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (widget.onClose != null)
                    IconButton(
                      tooltip: t('Back'),
                      onPressed: widget.onClose,
                      icon: const Icon(
                        AppIcons.back,
                        size: 20,
                        color: AppTheme.zinc200,
                      ),
                    ),
                  Expanded(
                    child: Text(
                      t('Podcasts'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.displayStyle(
                        fontSize: widget.embeddedMobile ? 22 : 26,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: t('Import OPML'),
                    onPressed: _busy ? null : _importOpml,
                    icon: const Icon(
                      AppIcons.fileUpload,
                      size: 20,
                      color: AppTheme.zinc300,
                    ),
                  ),
                  IconButton(
                    tooltip: t('Export OPML'),
                    onPressed: _busy ? null : _exportOpml,
                    icon: const Icon(
                      AppIcons.upload,
                      size: 20,
                      color: AppTheme.zinc300,
                    ),
                  ),
                  IconButton(
                    tooltip: t('Refresh all'),
                    onPressed: _busy ? null : _refreshAll,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            AppIcons.refresh,
                            size: 20,
                            color: AppTheme.zinc300,
                          ),
                  ),
                  IconButton(
                    tooltip: t('Podcast Index API'),
                    onPressed: _showPodcastIndexDialog,
                    icon: Icon(
                      AppIcons.lock,
                      size: 19,
                      color: ctrl.podcastIndexHasSecret
                          ? AppTheme.statusOk
                          : AppTheme.zinc300,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                height: 42,
                decoration: BoxDecoration(
                  color: AppTheme.zinc900,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  border: Border.all(color: AppTheme.hairline),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 12),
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
                        controller: _searchCtrl,
                        onSubmitted: (_) => _handleSearch(),
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: AppTheme.zinc100,
                        ),
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                          hintText: t(
                            'Search podcasts or paste an RSS / Apple Podcasts link',
                          ),
                          hintStyle: const TextStyle(
                            fontSize: 13,
                            color: AppTheme.zinc500,
                          ),
                        ),
                      ),
                    ),
                    if (_busy || _searchingDirectory)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      TextButton(
                        onPressed: _handleSearch,
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: AppTheme.editorialPaper,
                        ),
                        child: Text(t('Search')),
                      ),
                  ],
                ),
              ),
              if (ctrl.offlineMode || ctrl.netSettings?.podcasts == false) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc900,
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(color: AppTheme.hairline),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        AppIcons.cloud,
                        size: 15,
                        color: AppTheme.zinc400,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          t(
                            'Offline mode is active — podcast network features are paused.',
                          ),
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _directoryActive
              ? _buildDirectory(hPad)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
                      child: Row(
                        children: [
                          _PodcastChip(
                            label: t('Shows'),
                            active: _section == 0,
                            onTap: () => setState(() => _section = 0),
                          ),
                          const SizedBox(width: 8),
                          _PodcastChip(
                            label: t('Latest'),
                            active: _section == 1,
                            onTap: () => setState(() => _section = 1),
                          ),
                          const SizedBox(width: 8),
                          _PodcastChip(
                            label: t('In Progress'),
                            active: _section == 2,
                            onTap: () => setState(() => _section = 2),
                          ),
                          const SizedBox(width: 8),
                          _PodcastChip(
                            label: t('Downloads'),
                            active: _section == 3,
                            onTap: () => setState(() => _section = 3),
                          ),
                        ],
                      ),
                    ),
                    Expanded(child: _buildSection(hPad)),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildDirectory(double hPad) {
    if (_searchingDirectory) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_directory.isEmpty) {
      return Center(
        child: Text(
          t('No podcasts found.'),
          style: const TextStyle(color: AppTheme.zinc400),
        ),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 120),
      itemCount: _directory.length,
      itemBuilder: (context, index) {
        final show = _directory[index];
        final busy = _subscribing.contains(show.hashCode);
        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppTheme.zinc900,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(color: AppTheme.hairline),
          ),
          child: Row(
            children: [
              PodcastRemoteImage(
                controller: ctrl,
                url: show.artworkUrl,
                size: 56,
                iconSize: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      show.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (show.author.isNotEmpty) show.author,
                        if (show.genre != null && show.genre!.isNotEmpty)
                          show.genre!,
                        if (show.episodeCount != null)
                          t('{n} episodes', {'n': show.episodeCount}),
                      ].join(' · '),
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
              const SizedBox(width: 8),
              TextButton(
                onPressed: (busy || show.feedUrl == null)
                    ? null
                    : () => _subscribeDirectoryShow(show),
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.editorialInk,
                  backgroundColor: AppTheme.editorialPaper,
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                ),
                child: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        t('Subscribe'),
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSection(double hPad) {
    switch (_section) {
      case 0:
        return _buildShows(hPad);
      case 1:
        return _EpisodeList(
          controller: ctrl,
          feedId: null,
          filter: 'all',
          refreshKey: _refreshNonce,
          showShowTitle: true,
          onOpenFeed: (feedId) => _openShowById(feedId),
        );
      case 2:
        return _EpisodeList(
          controller: ctrl,
          feedId: null,
          filter: 'inProgress',
          refreshKey: _refreshNonce,
          showShowTitle: true,
          onOpenFeed: (feedId) => _openShowById(feedId),
        );
      default:
        return _buildDownloads(hPad);
    }
  }

  void _openShowById(PlatformInt64 feedId) {
    final match = _shows.where((s) => s.id == feedId);
    if (match.isNotEmpty) {
      _openShow(match.first);
      return;
    }
    _openShow(
      UiPodcastFeed(
        id: feedId,
        feedUrl: '',
        title: t('Podcast'),
        author: '',
        description: '',
        explicit: false,
        categories: const [],
        errorCount: 0,
        subscribed: true,
        autoDownload: false,
        episodeCount: 0,
      ),
    );
  }

  Widget _buildShows(double hPad) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_shows.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(AppIcons.podcasts, size: 42, color: AppTheme.zinc500),
              const SizedBox(height: 12),
              Text(
                t(
                  'No podcast subscriptions yet. Search above or paste an RSS feed link.',
                ),
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.zinc400),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth - hPad * 2;
        final cols = (maxW / 190).floor().clamp(2, 6);
        const spacing = 14.0;
        final cardW = ((maxW - spacing * (cols - 1)) / cols).clamp(
          120.0,
          240.0,
        );
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 120),
          child: Wrap(
            spacing: spacing,
            runSpacing: 18,
            children: [
              for (final show in _shows)
                SizedBox(
                  width: cardW,
                  child: _PodcastShowCard(
                    show: show,
                    coverSize: cardW,
                    onTap: () => _openShow(show),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDownloads(double hPad) {
    final info = _storage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
          child: Text(
            info == null
                ? t('Downloads')
                : t('{n} downloaded · {size}', {
                    'n': info.downloadedCount,
                    'size': formatPodcastBytes(info.totalBytes.toInt()),
                  }),
            style: AppTheme.monoStyle(fontSize: 11.5, color: AppTheme.zinc400),
          ),
        ),
        Expanded(
          child: _downloads.isEmpty
              ? Center(
                  child: Text(
                    t('No podcast downloads yet.'),
                    style: const TextStyle(color: AppTheme.zinc400),
                  ),
                )
              : ListView.builder(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 120),
                  itemCount: _downloads.length,
                  itemBuilder: (context, index) => _PodcastEpisodeRow(
                    episode: _downloads[index],
                    controller: ctrl,
                    showShowTitle: true,
                    onChanged: _reload,
                    onOpenFeed: (feedId) => _openShowById(feedId),
                  ),
                ),
        ),
      ],
    );
  }
}

class _PodcastChip extends StatelessWidget {
  const _PodcastChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? AppTheme.editorialPaper : AppTheme.zinc900,
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          border: Border.all(
            color: active ? AppTheme.editorialPaper : AppTheme.hairline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: active ? AppTheme.editorialInk : AppTheme.zinc300,
          ),
        ),
      ),
    );
  }
}

class _PodcastShowCard extends StatefulWidget {
  const _PodcastShowCard({
    required this.show,
    required this.coverSize,
    required this.onTap,
  });

  final UiPodcastFeed show;
  final double coverSize;
  final VoidCallback onTap;

  @override
  State<_PodcastShowCard> createState() => _PodcastShowCardState();
}

class _PodcastShowCardState extends State<_PodcastShowCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final show = widget.show;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: _hovered
                ? AppTheme.zinc900.withValues(alpha: 0.85)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CoverArt(
                path: show.imagePath,
                size: widget.coverSize - 16,
                borderRadius: AppTheme.radiusXs,
                iconSize: 32,
                fallbackIcon: AppIcons.podcasts,
              ),
              const SizedBox(height: 10),
              Text(
                show.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  color: AppTheme.zinc100,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                show.author.isNotEmpty
                    ? show.author
                    : t('{n} episodes', {'n': show.episodeCount}),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: AppTheme.zinc400),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PodcastShowDetail extends StatefulWidget {
  const _PodcastShowDetail({
    required this.controller,
    required this.feedId,
    required this.onBack,
    required this.embeddedMobile,
    this.initialFeed,
  });

  final PlayerController controller;
  final PlatformInt64 feedId;
  final UiPodcastFeed? initialFeed;
  final VoidCallback onBack;
  final bool embeddedMobile;

  @override
  State<_PodcastShowDetail> createState() => _PodcastShowDetailState();
}

class _PodcastShowDetailState extends State<_PodcastShowDetail> {
  UiPodcastFeed? _feed;
  String _filter = 'all';
  String? _query;
  final TextEditingController _episodeSearchCtrl = TextEditingController();
  int _episodeRefreshKey = 0;
  int _seenRevision = -1;
  bool _refreshing = false;
  bool _busy = false;
  bool _descExpanded = false;

  PlayerController get ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _feed = widget.initialFeed;
    _seenRevision = ctrl.libraryRevision;
    ctrl.addListener(_onControllerChanged);
    unawaited(_loadFeed());
  }

  @override
  void dispose() {
    ctrl.removeListener(_onControllerChanged);
    _episodeSearchCtrl.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    if (ctrl.libraryRevision != _seenRevision) {
      _seenRevision = ctrl.libraryRevision;
      unawaited(_loadFeed());
      setState(() => _episodeRefreshKey++);
    }
  }

  Future<void> _loadFeed() async {
    final feed = await ctrl.fetchPodcastFeed(widget.feedId);
    if (mounted && feed != null) {
      setState(() => _feed = feed);
    }
  }

  Future<void> _refreshFeed() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    final result = await ctrl.refreshPodcastFeed(widget.feedId);
    if (!mounted) return;
    setState(() {
      _refreshing = false;
      _episodeRefreshKey++;
    });
    if (result == null) return;
    if (result.error != null) {
      _snack(t('Refresh failed: {error}', {'error': result.error!}));
    } else if (result.notModified) {
      _snack(t('Already up to date'));
    } else {
      _snack(
        t('Refreshed: {added} new episode(s)', {'added': result.addedEpisodes}),
      );
    }
    await _loadFeed();
  }

  Future<void> _playLatest() async {
    if (_busy) return;
    setState(() => _busy = true);
    var page = await ctrl.fetchPodcastEpisodesPage(
      feedId: widget.feedId,
      offset: 0,
      limit: 1,
      filter: 'unplayed',
    );
    if (page == null || page.items.isEmpty) {
      page = await ctrl.fetchPodcastEpisodesPage(
        feedId: widget.feedId,
        offset: 0,
        limit: 1,
        filter: 'all',
      );
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (page != null && page.items.isNotEmpty) {
      await ctrl.playPodcastEpisode(page.items.first.id.toInt());
    } else {
      _snack(t('No episodes to play yet.'));
    }
  }

  Future<void> _unsubscribe() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(t('Unsubscribe')),
        content: Text(
          t(
            'Unsubscribe from this podcast? Downloaded episodes will be deleted.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(t('Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppTheme.danger),
            child: Text(t('Unsubscribe')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ctrl.removePodcastSubscription(widget.feedId.toInt());
    if (mounted) widget.onBack();
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

  @override
  Widget build(BuildContext context) {
    final feed = _feed;
    final hPad = widget.embeddedMobile ? 16.0 : 24.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            hPad,
            widget.embeddedMobile ? 4 : 16,
            hPad,
            10,
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: t('Back'),
                onPressed: widget.onBack,
                icon: const Icon(
                  AppIcons.back,
                  size: 20,
                  color: AppTheme.zinc200,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  feed?.title ?? t('Podcast'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.displayStyle(
                    fontSize: widget.embeddedMobile ? 19 : 22,
                    color: AppTheme.editorialPaper,
                  ),
                ),
              ),
              IconButton(
                tooltip: t('Refresh'),
                onPressed: _refreshing ? null : _refreshFeed,
                icon: _refreshing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(
                        AppIcons.refresh,
                        size: 19,
                        color: AppTheme.zinc300,
                      ),
              ),
              PopupMenuButton<String>(
                tooltip: t('More'),
                color: AppTheme.zinc900,
                onSelected: (value) {
                  if (value == 'unsubscribe') {
                    unawaited(_unsubscribe());
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'unsubscribe',
                    child: Row(
                      children: [
                        const Icon(
                          AppIcons.delete,
                          size: 16,
                          color: AppTheme.danger,
                        ),
                        const SizedBox(width: 10),
                        Text(t('Unsubscribe')),
                      ],
                    ),
                  ),
                ],
                icon: const Icon(
                  AppIcons.more,
                  size: 19,
                  color: AppTheme.zinc300,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _EpisodeList(
            controller: ctrl,
            feedId: widget.feedId,
            filter: _filter,
            query: _query,
            refreshKey: _episodeRefreshKey,
            showShowTitle: false,
            header: feed == null
                ? null
                : Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CoverArt(
                              path: feed.imagePath,
                              size: widget.embeddedMobile ? 88 : 120,
                              borderRadius: AppTheme.radiusXs,
                              iconSize: 32,
                              fallbackIcon: AppIcons.podcasts,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    feed.title,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.zinc100,
                                    ),
                                  ),
                                  if (feed.author.isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      feed.author,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        color: AppTheme.zinc400,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 4),
                                  Text(
                                    t('{n} episodes', {'n': feed.episodeCount}),
                                    style: AppTheme.monoStyle(
                                      fontSize: 11,
                                      color: AppTheme.zinc500,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      _PlayPillButton(
                                        busy: _busy,
                                        onTap: _playLatest,
                                        label: t('Play latest'),
                                      ),
                                      _OutlinePillButton(
                                        icon: AppIcons.circleCheck,
                                        label: t('Following'),
                                        active: true,
                                        onTap: _unsubscribe,
                                      ),
                                      _OutlinePillButton(
                                        icon: AppIcons.download,
                                        label: feed.autoDownload
                                            ? t('Auto-download on')
                                            : t('Auto-download off'),
                                        active: feed.autoDownload,
                                        onTap: () async {
                                          await ctrl.setPodcastAutoDownload(
                                            feed.id.toInt(),
                                            !feed.autoDownload,
                                          );
                                          await _loadFeed();
                                        },
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (feed.description.trim().isNotEmpty) ...[
                          const SizedBox(height: 10),
                          InkWell(
                            onTap: () =>
                                setState(() => _descExpanded = !_descExpanded),
                            child: Text(
                              feed.description.trim(),
                              maxLines: _descExpanded ? null : 3,
                              overflow: _descExpanded
                                  ? TextOverflow.visible
                                  : TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                height: 1.4,
                                color: AppTheme.zinc400,
                              ),
                            ),
                          ),
                        ],
                        if (feed.lastError != null &&
                            feed.lastError!.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            feed.lastError!,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AppTheme.statusWarn,
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Container(
                          height: 38,
                          decoration: BoxDecoration(
                            color: AppTheme.zinc900,
                            borderRadius: BorderRadius.circular(
                              AppTheme.radiusXs,
                            ),
                            border: Border.all(color: AppTheme.hairline),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Row(
                            children: [
                              const Icon(
                                AppIcons.search,
                                size: 16,
                                color: AppTheme.zinc400,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: TextField(
                                  controller: _episodeSearchCtrl,
                                  onSubmitted: (value) => setState(() {
                                    _query = value.trim().isEmpty
                                        ? null
                                        : value.trim();
                                    _episodeRefreshKey++;
                                  }),
                                  onChanged: (value) {
                                    if (value.trim().isEmpty &&
                                        _query != null) {
                                      setState(() {
                                        _query = null;
                                        _episodeRefreshKey++;
                                      });
                                    }
                                  },
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: AppTheme.zinc100,
                                  ),
                                  decoration: InputDecoration(
                                    border: InputBorder.none,
                                    isDense: true,
                                    hintText: t('Search episodes'),
                                    hintStyle: const TextStyle(
                                      fontSize: 12.5,
                                      color: AppTheme.zinc500,
                                    ),
                                  ),
                                ),
                              ),
                              if (_query != null)
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () {
                                    _episodeSearchCtrl.clear();
                                    setState(() {
                                      _query = null;
                                      _episodeRefreshKey++;
                                    });
                                  },
                                  icon: const Icon(
                                    AppIcons.close,
                                    size: 15,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              IconButton(
                                tooltip: t('Search'),
                                visualDensity: VisualDensity.compact,
                                onPressed: () => setState(() {
                                  final text = _episodeSearchCtrl.text.trim();
                                  _query = text.isEmpty ? null : text;
                                  _episodeRefreshKey++;
                                }),
                                icon: const Icon(
                                  AppIcons.arrowForward,
                                  size: 16,
                                  color: AppTheme.zinc300,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final entry in [
                                ('all', t('All')),
                                ('unplayed', t('Unplayed')),
                                ('inProgress', t('In Progress')),
                                ('downloaded', t('Downloaded')),
                              ]) ...[
                                _PodcastChip(
                                  label: entry.$2,
                                  active: _filter == entry.$1,
                                  onTap: () => setState(() {
                                    _filter = entry.$1;
                                    _episodeRefreshKey++;
                                  }),
                                ),
                                const SizedBox(width: 8),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ],
    );
  }
}

class _PlayPillButton extends StatelessWidget {
  const _PlayPillButton({
    required this.busy,
    required this.onTap,
    required this.label,
  });

  final bool busy;
  final VoidCallback onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: busy ? null : onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: AppTheme.editorialPaper,
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy)
              const SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              const Icon(AppIcons.play, size: 14, color: AppTheme.editorialInk),
            const SizedBox(width: 6),
            Text(
              label,
              style: AppTheme.monoStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppTheme.editorialInk,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OutlinePillButton extends StatelessWidget {
  const _OutlinePillButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: active ? AppTheme.zinc800 : Colors.transparent,
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          border: Border.all(
            color: active ? AppTheme.hairlineStrong : AppTheme.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: AppTheme.zinc300),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: AppTheme.zinc300,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EpisodeList extends StatefulWidget {
  const _EpisodeList({
    required this.controller,
    required this.feedId,
    required this.filter,
    required this.refreshKey,
    required this.showShowTitle,
    this.query,
    this.onOpenFeed,
    this.header,
  });

  final PlayerController controller;
  final PlatformInt64? feedId;
  final String filter;
  final String? query;
  final int refreshKey;
  final bool showShowTitle;
  final ValueChanged<PlatformInt64>? onOpenFeed;
  final Widget? header;

  @override
  State<_EpisodeList> createState() => _EpisodeListState();
}

class _EpisodeListState extends State<_EpisodeList> {
  static const int _pageSize = 50;
  final ScrollController _scroll = ScrollController();
  final List<UiPodcastEpisode> _items = [];
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  int _epoch = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    unawaited(_load(reset: true));
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _EpisodeList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feedId != widget.feedId ||
        oldWidget.filter != widget.filter ||
        oldWidget.query != widget.query ||
        oldWidget.refreshKey != widget.refreshKey) {
      unawaited(_load(reset: true));
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loadingMore) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 320) {
      unawaited(_load(reset: false));
    }
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      _loading = true;
      if (mounted) setState(() {});
    } else {
      if (_loadingMore || _items.length >= _total) return;
      _loadingMore = true;
    }
    final epoch = ++_epoch;
    final offset = reset ? 0 : _items.length;
    final page = widget.feedId != null
        ? await widget.controller.fetchPodcastEpisodesPage(
            feedId: widget.feedId!,
            offset: offset,
            limit: _pageSize,
            filter: widget.filter,
            query: widget.query,
          )
        : await widget.controller.fetchPodcastLatestEpisodes(
            offset: offset,
            limit: _pageSize,
            filter: widget.filter,
            query: widget.query,
          );
    if (!mounted || epoch != _epoch) return;
    setState(() {
      if (page != null) {
        if (reset) {
          _items
            ..clear()
            ..addAll(page.items);
        } else {
          _items.addAll(page.items);
        }
        _total = page.total;
      }
      _loading = false;
      _loadingMore = false;
    });
  }

  Future<void> _reload() => _load(reset: true);

  @override
  Widget build(BuildContext context) {
    final header = widget.header;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 120;
    if (_loading && _items.isEmpty) {
      if (header == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return ListView(
        padding: EdgeInsets.only(bottom: bottomPad),
        children: [
          header,
          const Padding(
            padding: EdgeInsets.all(28),
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }
    if (_items.isEmpty) {
      final empty = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t('No episodes found.'),
            style: const TextStyle(color: AppTheme.zinc400),
          ),
        ),
      );
      if (header == null) return empty;
      return ListView(
        padding: EdgeInsets.only(bottom: bottomPad),
        children: [header, empty],
      );
    }
    final leading = header == null ? 0 : 1;
    return ListView.builder(
      controller: _scroll,
      padding: EdgeInsets.only(bottom: bottomPad),
      itemCount: leading + _items.length + (_loadingMore ? 1 : 0),
      itemBuilder: (context, index) {
        if (leading == 1 && index == 0) {
          return header!;
        }
        final itemIndex = index - leading;
        if (itemIndex >= _items.length) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: _PodcastEpisodeRow(
            episode: _items[itemIndex],
            controller: widget.controller,
            showShowTitle: widget.showShowTitle,
            onChanged: _reload,
            onOpenFeed: widget.onOpenFeed,
          ),
        );
      },
    );
  }
}

class _PodcastEpisodeRow extends StatefulWidget {
  const _PodcastEpisodeRow({
    required this.episode,
    required this.controller,
    required this.showShowTitle,
    required this.onChanged,
    this.onOpenFeed,
  });

  final UiPodcastEpisode episode;
  final PlayerController controller;
  final bool showShowTitle;
  final Future<void> Function() onChanged;
  final ValueChanged<PlatformInt64>? onOpenFeed;

  @override
  State<_PodcastEpisodeRow> createState() => _PodcastEpisodeRowState();
}

class _PodcastEpisodeRowState extends State<_PodcastEpisodeRow> {
  bool _hovered = false;

  Future<void> _handleMenu(String action) async {
    final ctrl = widget.controller;
    final ep = widget.episode;
    final id = ep.id.toInt();
    switch (action) {
      case 'play':
        await ctrl.playPodcastEpisode(id);
      case 'playNext':
        await ctrl.enqueuePodcastEpisode(id, playNext: true);
      case 'queue':
        await ctrl.enqueuePodcastEpisode(id);
      case 'togglePlayed':
        await ctrl.setPodcastEpisodeCompleted(id, !ep.completed);
      case 'download':
        await ctrl.downloadPodcastEpisode(id);
      case 'cancel':
        await ctrl.cancelPodcastDownload(id);
      case 'delete':
        await ctrl.deletePodcastDownload(id);
      case 'notes':
        if (mounted) _showEpisodeNotes(context, ep);
        return;
      case 'chapters':
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (_) =>
                _PodcastChaptersDialog(controller: ctrl, episode: ep),
          );
        }
        return;
      case 'transcripts':
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (_) =>
                _PodcastTranscriptDialog(controller: ctrl, episode: ep),
          );
        }
        return;
      case 'sources':
        if (mounted) {
          await showDialog<void>(
            context: context,
            builder: (_) =>
                _PodcastSourcesDialog(controller: ctrl, episode: ep),
          );
        }
        await widget.onChanged();
        return;
    }
    await widget.onChanged();
  }

  void _showEpisodeNotes(BuildContext context, UiPodcastEpisode ep) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: AppTheme.zinc900,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          side: const BorderSide(color: AppTheme.hairline),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        ep.title,
                        style: AppTheme.displayStyle(
                          fontSize: 20,
                          color: AppTheme.editorialPaper,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: t('Close'),
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      icon: const Icon(
                        AppIcons.close,
                        size: 18,
                        color: AppTheme.zinc400,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    ep.feedTitle,
                    formatPodcastDate(ep.publishedAt),
                    formatPodcastDuration(ep.durationMs),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  style: AppTheme.monoStyle(
                    fontSize: 11,
                    color: AppTheme.zinc400,
                  ),
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: SingleChildScrollView(
                    child: Text(
                      ep.descriptionText.trim().isEmpty
                          ? t('No description.')
                          : ep.descriptionText,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.5,
                        color: AppTheme.zinc200,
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

  @override
  Widget build(BuildContext context) {
    final ep = widget.episode;
    final ctrl = widget.controller;
    final activePath = ctrl.snapshot.current?.path;
    final isActive =
        activePath == ep.enclosureUrl ||
        (ep.downloadedPath != null && activePath == ep.downloadedPath) ||
        (ep.selectedEnclosureUrl != null &&
            activePath == ep.selectedEnclosureUrl);
    final progress =
        (ep.durationMs != null &&
            ep.durationMs! > 0 &&
            ep.positionMs > 0 &&
            !ep.completed)
        ? (ep.positionMs / ep.durationMs!).clamp(0.0, 1.0)
        : 0.0;
    final isDownloading = ep.downloadState == 'downloading';

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        onTap: () async {
          if (isActive) {
            await ctrl.togglePause();
          } else {
            await ctrl.playPodcastEpisode(ep.id.toInt());
          }
          await widget.onChanged();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: _hovered || isActive
                ? AppTheme.zinc900.withValues(alpha: 0.7)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                margin: const EdgeInsets.only(top: 2),
                decoration: BoxDecoration(
                  color: AppTheme.zinc800,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  border: Border.all(color: AppTheme.hairline),
                ),
                alignment: Alignment.center,
                child: Icon(
                  isActive ? AppIcons.pause : AppIcons.play,
                  size: 17,
                  color: isActive ? AppTheme.editorialPaper : AppTheme.zinc300,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ep.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: ep.completed && !isActive
                            ? AppTheme.zinc500
                            : AppTheme.zinc100,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        if (widget.showShowTitle &&
                            ep.feedTitle.isNotEmpty) ...[
                          Flexible(
                            child: InkWell(
                              onTap: widget.onOpenFeed == null
                                  ? null
                                  : () => widget.onOpenFeed!(ep.feedId),
                              child: Text(
                                ep.feedTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const Text(
                            '·',
                            style: TextStyle(color: AppTheme.zinc500),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          [
                            formatPodcastDate(ep.publishedAt),
                            formatPodcastDuration(ep.durationMs),
                          ].where((s) => s.isNotEmpty).join(' · '),
                          style: AppTheme.monoStyle(
                            fontSize: 10.5,
                            color: AppTheme.zinc500,
                          ),
                        ),
                      ],
                    ),
                    if (ep.descriptionText.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        ep.descriptionText.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ],
                    if (progress > 0.0) ...[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(1),
                        child: LinearProgressIndicator(
                          value: progress,
                          minHeight: 2,
                          backgroundColor: AppTheme.zinc700,
                          valueColor: const AlwaysStoppedAnimation(
                            AppTheme.editorialPaper,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (ep.completed)
                const Padding(
                  padding: EdgeInsets.only(top: 3),
                  child: Icon(
                    AppIcons.circleCheck,
                    size: 16,
                    color: AppTheme.statusOk,
                  ),
                )
              else if (isDownloading)
                const Padding(
                  padding: EdgeInsets.only(top: 3),
                  child: SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (ep.downloadState == 'downloaded')
                const Padding(
                  padding: EdgeInsets.only(top: 3),
                  child: Icon(
                    AppIcons.download,
                    size: 15,
                    color: AppTheme.accent400,
                  ),
                )
              else if (ep.downloadState == 'error')
                Tooltip(
                  message: ep.downloadError ?? t('Download failed'),
                  child: const Padding(
                    padding: EdgeInsets.only(top: 3),
                    child: Icon(
                      AppIcons.warning,
                      size: 15,
                      color: AppTheme.statusWarn,
                    ),
                  ),
                ),
              PopupMenuButton<String>(
                tooltip: t('More'),
                color: AppTheme.zinc900,
                padding: EdgeInsets.zero,
                iconSize: 18,
                onSelected: (value) => unawaited(_handleMenu(value)),
                itemBuilder: (_) => [
                  _menuItem('play', AppIcons.play, t('Play')),
                  _menuItem('playNext', AppIcons.playlistPlay, t('Play next')),
                  _menuItem('queue', AppIcons.playlistAdd, t('Add to queue')),
                  _menuItem(
                    'togglePlayed',
                    AppIcons.circleCheck,
                    ep.completed ? t('Mark as unplayed') : t('Mark as played'),
                  ),
                  if (ep.downloadState == 'downloaded')
                    _menuItem('delete', AppIcons.delete, t('Delete download'))
                  else if (isDownloading)
                    _menuItem('cancel', AppIcons.close, t('Cancel download'))
                  else
                    _menuItem(
                      'download',
                      AppIcons.download,
                      ep.downloadState == 'removed'
                          ? t('Download again')
                          : t('Download'),
                    ),
                  if (ep.chaptersUrl != null &&
                      ep.chaptersUrl!.trim().isNotEmpty)
                    _menuItem('chapters', AppIcons.list, t('Chapters')),
                  if (ep.transcripts.isNotEmpty)
                    _menuItem('transcripts', AppIcons.file, t('Transcript')),
                  if (ep.alternates.isNotEmpty)
                    _menuItem(
                      'sources',
                      AppIcons.swapHoriz,
                      t('Audio sources'),
                    ),
                  if (ep.descriptionText.trim().isNotEmpty)
                    _menuItem('notes', AppIcons.file, t('Show notes')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _menuItem(String value, IconData icon, String label) {
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 16, color: AppTheme.zinc400),
          const SizedBox(width: 10),
          Text(label),
        ],
      ),
    );
  }
}

String formatPodcastClock(double seconds) {
  if (!seconds.isFinite || seconds < 0) return '0:00';
  final total = seconds.floor();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

bool _isPodcastEpisodeActive(PlayerController ctrl, UiPodcastEpisode ep) {
  final path = ctrl.snapshot.current?.path;
  if (path == null) return false;
  return path == ep.enclosureUrl ||
      (ep.downloadedPath != null && path == ep.downloadedPath) ||
      (ep.selectedEnclosureUrl != null && path == ep.selectedEnclosureUrl);
}

Future<void> _jumpToPodcastEpisodeTime(
  PlayerController ctrl,
  UiPodcastEpisode ep,
  double seconds,
) async {
  if (!_isPodcastEpisodeActive(ctrl, ep)) {
    await ctrl.playPodcastEpisode(ep.id.toInt());
  }
  await ctrl.seek(seconds);
}

class _PodcastDialogFrame extends StatelessWidget {
  const _PodcastDialogFrame({
    required this.title,
    required this.onClose,
    required this.child,
  });

  final String title;
  final VoidCallback onClose;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.displayStyle(
                        fontSize: 19,
                        color: AppTheme.editorialPaper,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: t('Close'),
                    onPressed: onClose,
                    icon: const Icon(
                      AppIcons.close,
                      size: 18,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class _PodcastChaptersDialog extends StatefulWidget {
  const _PodcastChaptersDialog({
    required this.controller,
    required this.episode,
  });

  final PlayerController controller;
  final UiPodcastEpisode episode;

  @override
  State<_PodcastChaptersDialog> createState() => _PodcastChaptersDialogState();
}

class _PodcastChaptersDialogState extends State<_PodcastChaptersDialog> {
  late final Future<List<UiPodcastChapter>?> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.controller.fetchPodcastChapters(widget.episode.id.toInt());
  }

  @override
  Widget build(BuildContext context) {
    return _PodcastDialogFrame(
      title: widget.episode.title,
      onClose: () => Navigator.of(context).pop(),
      child: FutureBuilder<List<UiPodcastChapter>?>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          final chapters = snapshot.data;
          if (chapters == null) {
            return Center(
              child: Text(
                t('Could not load chapters.'),
                style: const TextStyle(color: AppTheme.zinc400),
              ),
            );
          }
          if (chapters.isEmpty) {
            return Center(
              child: Text(
                t('No chapters.'),
                style: const TextStyle(color: AppTheme.zinc400),
              ),
            );
          }
          return ListView.builder(
            itemCount: chapters.length,
            itemBuilder: (context, index) {
              final chapter = chapters[index];
              final img = chapter.img;
              final safeImg =
                  img != null &&
                      (img.startsWith('http://') || img.startsWith('https://'))
                  ? img
                  : null;
              return InkWell(
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                onTap: () async {
                  await _jumpToPodcastEpisodeTime(
                    widget.controller,
                    widget.episode,
                    chapter.startTime,
                  );
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      if (safeImg != null) ...[
                        PodcastRemoteImage(
                          controller: widget.controller,
                          url: safeImg,
                          size: 40,
                          iconSize: 16,
                        ),
                        const SizedBox(width: 10),
                      ],
                      SizedBox(
                        width: 60,
                        child: Text(
                          formatPodcastClock(chapter.startTime),
                          style: AppTheme.monoStyle(
                            fontSize: 11,
                            color: AppTheme.zinc400,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              chapter.title.trim().isEmpty
                                  ? t('Untitled chapter')
                                  : chapter.title,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: AppTheme.zinc100,
                              ),
                            ),
                            if (chapter.endTime != null)
                              Text(
                                '${formatPodcastClock(chapter.startTime)} – ${formatPodcastClock(chapter.endTime!)}',
                                style: AppTheme.monoStyle(
                                  fontSize: 10.5,
                                  color: AppTheme.zinc500,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const Icon(
                        AppIcons.play,
                        size: 15,
                        color: AppTheme.zinc500,
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class _PodcastTranscriptDialog extends StatefulWidget {
  const _PodcastTranscriptDialog({
    required this.controller,
    required this.episode,
  });

  final PlayerController controller;
  final UiPodcastEpisode episode;

  @override
  State<_PodcastTranscriptDialog> createState() =>
      _PodcastTranscriptDialogState();
}

class _PodcastTranscriptDialogState extends State<_PodcastTranscriptDialog> {
  int _index = 0;
  bool _loading = true;
  UiPodcastTranscript? _transcript;

  @override
  void initState() {
    super.initState();
    final transcripts = widget.episode.transcripts;
    if (transcripts.isNotEmpty) {
      final wanted = AppStrings.isTurkish ? 'tr' : 'en';
      final match = transcripts.indexWhere(
        (t) => (t.language ?? '').toLowerCase().startsWith(wanted),
      );
      if (match > 0) _index = match;
    }
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _transcript = null;
    });
    final result = await widget.controller.fetchPodcastTranscript(
      widget.episode.id.toInt(),
      _index,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _transcript = result;
    });
  }

  int? _activeCue(List<UiPodcastTranscriptCue> cues, double position) {
    int lo = 0;
    int hi = cues.length - 1;
    int found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (cues[mid].startTime <= position) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found < 0) return null;
    final cue = cues[found];
    if (cue.endTime != null && position > cue.endTime! + 0.75) return null;
    return found;
  }

  String _transcriptLabel(UiPodcastTranscriptRef ref) {
    final parts = <String>[
      if (ref.language != null && ref.language!.isNotEmpty)
        ref.language!.toUpperCase(),
      if (ref.mimeType != null && ref.mimeType!.isNotEmpty) ref.mimeType!,
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    final tail = ref.url.split('/').last;
    return tail.length > 24 ? '${tail.substring(0, 24)}…' : tail;
  }

  @override
  Widget build(BuildContext context) {
    final transcripts = widget.episode.transcripts;
    return _PodcastDialogFrame(
      title: t('Transcript'),
      onClose: () => Navigator.of(context).pop(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (transcripts.length > 1) ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < transcripts.length; i++) ...[
                    _PodcastChip(
                      label: _transcriptLabel(transcripts[i]),
                      active: i == _index,
                      onTap: () {
                        if (i == _index) return;
                        _index = i;
                        unawaited(_load());
                      },
                    ),
                    const SizedBox(width: 8),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _transcript == null
                ? Center(
                    child: Text(
                      t('Could not load transcript.'),
                      style: const TextStyle(color: AppTheme.zinc400),
                    ),
                  )
                : _transcript!.cues.isEmpty
                ? Center(
                    child: Text(
                      t('No transcript cues.'),
                      style: const TextStyle(color: AppTheme.zinc400),
                    ),
                  )
                : ListenableBuilder(
                    listenable: widget.controller,
                    builder: (context, _) {
                      final cues = _transcript!.cues;
                      return ValueListenableBuilder<double>(
                        valueListenable: widget.controller.positionNotifier,
                        builder: (context, position, _) {
                          final active = _isPodcastEpisodeActive(
                            widget.controller,
                            widget.episode,
                          );
                          final activeIndex = active
                              ? _activeCue(cues, position)
                              : null;
                          return ListView.builder(
                            itemCount: cues.length,
                            itemBuilder: (context, index) {
                              final cue = cues[index];
                              final isActive = index == activeIndex;
                              return InkWell(
                                borderRadius: BorderRadius.circular(
                                  AppTheme.radiusXs,
                                ),
                                onTap: () => _jumpToPodcastEpisodeTime(
                                  widget.controller,
                                  widget.episode,
                                  cue.startTime,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                    horizontal: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isActive
                                        ? AppTheme.zinc800
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(
                                      AppTheme.radiusXs,
                                    ),
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      SizedBox(
                                        width: 52,
                                        child: Text(
                                          formatPodcastClock(cue.startTime),
                                          style: AppTheme.monoStyle(
                                            fontSize: 10.5,
                                            color: isActive
                                                ? AppTheme.zinc200
                                                : AppTheme.zinc500,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            if (cue.speaker != null &&
                                                cue.speaker!.isNotEmpty)
                                              Text(
                                                cue.speaker!,
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                  color: AppTheme.zinc400,
                                                ),
                                              ),
                                            Text(
                                              cue.text,
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                height: 1.4,
                                                color: isActive
                                                    ? AppTheme.zinc50
                                                    : AppTheme.zinc200,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _PodcastSourcesDialog extends StatelessWidget {
  const _PodcastSourcesDialog({
    required this.controller,
    required this.episode,
  });

  final PlayerController controller;
  final UiPodcastEpisode episode;

  @override
  Widget build(BuildContext context) {
    final selected = episode.selectedEnclosureUrl ?? episode.enclosureUrl;
    final options = <(String, String, String)>[
      (
        episode.enclosureUrl,
        t('Original source'),
        [episode.mimeType ?? ''].where((s) => s.isNotEmpty).join(' · '),
      ),
      for (final a in episode.alternates)
        (
          a.url,
          (a.title != null && a.title!.trim().isNotEmpty)
              ? a.title!.trim()
              : t('Alternate source'),
          [
            if (a.mimeType != null && a.mimeType!.isNotEmpty) a.mimeType!,
            if (a.bitrate != null)
              '${(a.bitrate! / 1000).round().clamp(1, 99999)} kbps',
          ].join(' · '),
        ),
    ];
    return _PodcastDialogFrame(
      title: t('Audio sources'),
      onClose: () => Navigator.of(context).pop(),
      child: ListView.builder(
        itemCount: options.length,
        itemBuilder: (context, index) {
          final option = options[index];
          final active = option.$1 == selected;
          return InkWell(
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            onTap: () async {
              await controller.setPodcastEpisodeEnclosure(
                episode.id.toInt(),
                option.$1 == episode.enclosureUrl ? null : option.$1,
              );
              await controller.playPodcastEpisode(episode.id.toInt());
              if (context.mounted) Navigator.of(context).pop();
            },
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
              decoration: BoxDecoration(
                color: active ? AppTheme.zinc800 : Colors.transparent,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(
                  color: active ? AppTheme.hairlineStrong : AppTheme.hairline,
                ),
              ),
              margin: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(
                    active ? AppIcons.circleCheck : AppIcons.circlePlay,
                    size: 18,
                    color: active ? AppTheme.statusOk : AppTheme.zinc400,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          option.$2,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.zinc100,
                          ),
                        ),
                        if (option.$3.isNotEmpty)
                          Text(
                            option.$3,
                            style: AppTheme.monoStyle(
                              fontSize: 10.5,
                              color: AppTheme.zinc500,
                            ),
                          ),
                      ],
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

class PodcastRemoteImage extends StatefulWidget {
  const PodcastRemoteImage({
    super.key,
    required this.controller,
    required this.url,
    required this.size,
    this.iconSize = 20,
  });

  final PlayerController controller;
  final String? url;
  final double size;
  final double iconSize;

  @override
  State<PodcastRemoteImage> createState() => PodcastRemoteImageState();
}

class PodcastRemoteImageState extends State<PodcastRemoteImage> {
  Future<String?>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PodcastRemoteImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _load();
    }
  }

  void _load() {
    final url = widget.url;
    if (url == null ||
        !(url.startsWith('http://') || url.startsWith('https://'))) {
      _future = null;
      return;
    }
    _future = widget.controller.fetchPodcastImage(url);
  }

  Widget _placeholder() {
    return Container(
      width: widget.size,
      height: widget.size,
      color: AppTheme.zinc800,
      alignment: Alignment.center,
      child: Icon(
        AppIcons.podcasts,
        size: widget.iconSize,
        color: AppTheme.zinc500,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final future = _future;
    if (future == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        child: _placeholder(),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: FutureBuilder<String?>(
          future: future,
          builder: (context, snapshot) {
            final path = snapshot.data;
            if (path == null || path.isEmpty) {
              return _placeholder();
            }
            return Image.file(
              File(path),
              width: widget.size,
              height: widget.size,
              fit: BoxFit.cover,
              cacheWidth: (widget.size * 3).round(),
              errorBuilder: (_, _, _) => _placeholder(),
            );
          },
        ),
      ),
    );
  }
}

/// Spotify-style show search: matches followed shows immediately, searches the
/// podcast directory for new ones and lets the user subscribe (or paste an RSS
/// / Apple Podcasts link) right from Search.
class PodcastSearchResults extends StatefulWidget {
  const PodcastSearchResults({
    super.key,
    required this.controller,
    required this.query,
    this.onOpenPodcastShow,
    this.embeddedMobile = false,
  });

  final PlayerController controller;
  final String query;
  final ValueChanged<PlatformInt64>? onOpenPodcastShow;
  final bool embeddedMobile;

  @override
  State<PodcastSearchResults> createState() => _PodcastSearchResultsState();
}

class _PodcastSearchResultsState extends State<PodcastSearchResults> {
  Timer? _debounce;
  int _epoch = 0;
  bool _loading = false;
  String _searchedQuery = '';
  List<UiPodcastDirectoryShow> _results = const [];
  final Set<String> _busy = {};

  PlayerController get ctrl => widget.controller;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(covariant PodcastSearchResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query.trim() != widget.query.trim() ||
        oldWidget.controller != widget.controller) {
      _schedule();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _schedule() {
    _debounce?.cancel();
    final q = widget.query.trim();
    if (q.length < 2 || _looksLikePodcastInput(q)) {
      _epoch++;
      if (_results.isNotEmpty || _loading) {
        setState(() {
          _results = const [];
          _loading = false;
          _searchedQuery = '';
        });
      }
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 320), () {
      if (!mounted) return;
      unawaited(_search(q));
    });
  }

  Future<void> _search(String query) async {
    final epoch = ++_epoch;
    setState(() {
      _loading = true;
      _searchedQuery = query;
    });
    final rows = await ctrl.searchPodcastsDirectory(query, limit: 12);
    if (!mounted || epoch != _epoch) return;
    setState(() {
      _loading = false;
      _results = rows ?? const [];
    });
  }

  Future<void> _subscribe(String input, String busyKey) async {
    if (_busy.contains(busyKey)) return;
    setState(() => _busy.add(busyKey));
    final feed = await ctrl.subscribePodcast(input);
    if (!mounted) return;
    setState(() => _busy.remove(busyKey));
    if (feed != null && widget.onOpenPodcastShow != null) {
      widget.onOpenPodcastShow!(feed.id);
    }
  }

  List<UiPodcastFeed> _localMatches() {
    final folded = foldTurkishSearch(widget.query.trim());
    final tokens = folded
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return const [];
    return ctrl.podcastShows.where((show) {
      final hay = foldTurkishSearch('${show.title} ${show.author}');
      return tokens.every(hay.contains);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.query.trim();
    if (query.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final hPad = widget.embeddedMobile ? 16.0 : 0.0;
        final local = _localMatches();
        final followedUrls = {
          for (final s in ctrl.podcastShows)
            if (s.feedUrl.isNotEmpty) s.feedUrl,
        };
        final directory = _results
            .where(
              (s) => s.feedUrl == null || !followedUrls.contains(s.feedUrl),
            )
            .take(8)
            .toList();
        final isLink = _looksLikePodcastInput(query);
        if (isLink) {
          final busy = _busy.contains(query);
          return Padding(
            padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 18),
            child: _PodcastSearchTile(
              controller: ctrl,
              title: t('Subscribe from link'),
              subtitle: query,
              artworkUrl: null,
              busy: busy,
              trailingLabel: t('Subscribe'),
              onTap: () => unawaited(_subscribe(query, query)),
            ),
          );
        }
        if (local.isEmpty && directory.isEmpty && !_loading) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                t('Podcasts & Shows'),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.zinc300,
                ),
              ),
              const SizedBox(height: 10),
              for (final show in local.take(5))
                _PodcastSearchTile(
                  controller: ctrl,
                  title: show.title,
                  subtitle: show.author.isNotEmpty
                      ? '${show.author} · ${t('Following')}'
                      : t('Following'),
                  artworkUrl: null,
                  coverPath: show.imagePath,
                  trailingLabel: null,
                  onTap: () => widget.onOpenPodcastShow?.call(show.id),
                ),
              for (final show in directory)
                _PodcastSearchTile(
                  controller: ctrl,
                  title: show.title,
                  subtitle: [
                    if (show.author.isNotEmpty) show.author,
                    if (show.genre != null && show.genre!.isNotEmpty)
                      show.genre!,
                    if (show.episodeCount != null)
                      t('{n} episodes', {'n': show.episodeCount}),
                  ].join(' · '),
                  artworkUrl: show.artworkUrl,
                  busy: show.feedUrl != null && _busy.contains(show.feedUrl),
                  trailingLabel: show.feedUrl == null ? null : t('Subscribe'),
                  onTap: show.feedUrl == null
                      ? null
                      : () =>
                            unawaited(_subscribe(show.feedUrl!, show.feedUrl!)),
                ),
              if (_loading)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        t('Searching podcasts...'),
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.zinc400,
                        ),
                      ),
                    ],
                  ),
                ),
              if (!_loading &&
                  _searchedQuery == query &&
                  directory.isEmpty &&
                  local.isEmpty)
                Text(
                  t('No podcasts found.'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.zinc400,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _PodcastSearchTile extends StatelessWidget {
  const _PodcastSearchTile({
    required this.controller,
    required this.title,
    required this.subtitle,
    required this.artworkUrl,
    required this.trailingLabel,
    required this.onTap,
    this.coverPath,
    this.busy = false,
  });

  final PlayerController controller;
  final String title;
  final String subtitle;
  final String? artworkUrl;
  final String? coverPath;
  final String? trailingLabel;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            if (coverPath != null)
              CoverArt(
                path: coverPath,
                size: 48,
                borderRadius: AppTheme.radiusXs,
                iconSize: 20,
                fallbackIcon: AppIcons.podcasts,
              )
            else
              PodcastRemoteImage(
                controller: controller,
                url: artworkUrl,
                size: 48,
                iconSize: 20,
              ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.zinc100,
                    ),
                  ),
                  if (subtitle.isNotEmpty) ...[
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
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (busy)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else if (trailingLabel != null)
              TextButton(
                onPressed: onTap,
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.editorialInk,
                  backgroundColor: AppTheme.editorialPaper,
                  visualDensity: VisualDensity.compact,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                ),
                child: Text(
                  trailingLabel!,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else if (onTap != null)
              const Icon(
                AppIcons.chevronRight,
                size: 18,
                color: AppTheme.zinc500,
              ),
          ],
        ),
      ),
    );
  }
}
