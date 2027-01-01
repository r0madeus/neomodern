import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/platform/android_audio_bridge.dart';
import 'package:neomodern/platform/flatpak.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/backup_settings_section.dart';
import 'package:neomodern/ui/batch_metadata_dialog.dart';
import 'package:neomodern/ui/modules_settings_section.dart';
import 'package:neomodern/ui/move_folder_dialog.dart';
import 'package:neomodern/ui/playlist_import_dialog.dart';
import 'package:neomodern/ui/problem_report_dialog.dart';
import 'package:neomodern/ui/quality_duplicates_view.dart';
import 'package:neomodern/ui/trash_dialog.dart';
import 'package:neomodern/ui/stream_cache_view.dart';
import 'package:neomodern/ui/sync_settings_section.dart';
import 'package:neomodern/ui/widgets/neomodern_logo.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';
import 'package:neomodern/ui/widgets/update_banner.dart';

enum SettingsCategory {
  general,
  audio,
  library,
  modules,
  sync,
  system,
}

class SettingsView extends StatefulWidget {
  const SettingsView({
    super.key,
    required this.controller,
    this.showTitle = true,
    this.initialCategory = SettingsCategory.general,
  });

  final PlayerController controller;
  final bool showTitle;
  final SettingsCategory initialCategory;

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  static const List<String> _bandLabels = [
    '31',
    '62',
    '125',
    '250',
    '500',
    '1k',
    '2k',
    '4k',
    '8k',
    '16k',
  ];

  double? _crossfadeDraft;
  double? _speedDraft;
  double? _preampDraft;
  List<double>? _gainsDraft;
  List<UiAudioOutputDevice> _audioDevices = const [];
  bool _loadingAudioDevices = false;
  bool _savingCachedLyrics = false;
  bool _sharingLyrics = false;
  late SettingsCategory _category;
  int _categoryDirection = 1;

  Future<void> _loadAudioDevices() async {
    if (Platform.isAndroid || _loadingAudioDevices) return;
    setState(() => _loadingAudioDevices = true);
    final devices = await widget.controller.listAudioDevices();
    if (!mounted) return;
    setState(() {
      _audioDevices = devices;
      _loadingAudioDevices = false;
    });
  }

  bool _show(SettingsCategory cat) => _category == cat;

  void _selectCategory(SettingsCategory next) {
    if (next == _category) return;
    setState(() {
      _categoryDirection = next.index >= _category.index ? 1 : -1;
      _category = next;
    });
  }

  String _appIcon = 'default';
  bool _switchingIcon = false;

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory;
    if (AndroidPlatformBridge.isAndroid) {
      unawaited(_loadAppIcon());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctrl = widget.controller;
      if (!ctrl.initialized) return;
      if (ctrl.lyricsCoverage == null) {
        unawaited(ctrl.refreshLyricsCoverage());
      }
      if (ctrl.lyricsShareStatus == null) {
        unawaited(ctrl.refreshLyricsShareStatus());
      }
      unawaited(ctrl.libraryMissingFolders());
      if (!Platform.isAndroid) {
        unawaited(_loadAudioDevices());
      }
    });
  }

  Future<void> _loadAppIcon() async {
    final current = await AndroidPlatformBridge.getAppIcon();
    if (mounted) {
      setState(() => _appIcon = current);
    }
  }

  Future<void> _selectAppIcon(String iconId) async {
    if (_switchingIcon || iconId == _appIcon) return;
    setState(() => _switchingIcon = true);
    try {
      final ok = await AndroidPlatformBridge.setAppIcon(iconId);
      if (ok && mounted) {
        setState(() => _appIcon = iconId);
      }
    } finally {
      if (mounted) {
        setState(() => _switchingIcon = false);
      }
    }
  }

  Future<void> _openMoveFolderDialog(UiFolderInfo folder) async {
    final result = await showMoveFolderDialog(
      context: context,
      controller: widget.controller,
      folder: folder,
    );
    if (result != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Moved folder ({n} tracks updated)', {
              'n': result.rewrittenTracks,
            }),
          ),
          behavior: SnackBarBehavior.floating,
          width: 320,
        ),
      );
    }
  }

  Future<void> _pickAndAddFolder() async {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: t('Select music folder'),
    );
    if (uri != null) {
      final path = uri.isScheme('file') ? uri.toFilePath() : uri.toString();
      if (path.isNotEmpty) {
        await widget.controller.addFolder(path);
      }
    }
  }

  Future<void> _importM3u() async {
    final imported = await showPlaylistImportDialog(
      context: context,
      controller: widget.controller,
    );
    if (imported != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(t('Imported playlist "{name}"', {'name': imported.name})),
          behavior: SnackBarBehavior.floating,
          width: 320,
        ),
      );
    }
  }

  Future<void> _showAcoustidKeyDialog(
    BuildContext context,
    PlayerController ctrl,
  ) async {
    final textCtrl = TextEditingController(text: ctrl.acoustidApiKey);
    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.zinc900,
        title: Text(
          t('AcoustID API Key'),
          style: const TextStyle(color: AppTheme.zinc100, fontSize: 16),
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t(
                  'Get a free application API key at acoustid.org/new-application and paste it here.',
                ),
                style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: textCtrl,
                autofocus: true,
                style: const TextStyle(fontSize: 13.5),
                decoration: InputDecoration(
                  labelText: t('API key'),
                  hintText: 'e.g. aBcDeFg123',
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (ctrl.acoustidApiKey.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(''),
              child: Text(t('Clear')),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(t('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(textCtrl.text.trim()),
            style: FilledButton.styleFrom(
              backgroundColor: AppTheme.accent500,
              foregroundColor: AppTheme.zinc950,
            ),
            child: Text(t('Save')),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (saved != null) {
      await ctrl.setAcoustidApiKey(saved);
    }
  }

  Future<void> _pickDownloadDir() async {
    final uri = await FilePicker.pickDirectory(
      dialogTitle: t('Select download folder'),
    );
    if (uri != null) {
      final path = uri.isScheme('file') ? uri.toFilePath() : uri.toString();
      if (path.isNotEmpty) {
        await widget.controller.setOnlineDownloadDir(path);
      }
    }
  }

  Future<void> _pickYtdlpPath() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: t('Select yt-dlp executable'),
    );
    if (files.isEmpty) return;
    final path = files.first.path;
    if (path != null && path.isNotEmpty) {
      await widget.controller.setOnlineYtdlpPath(path);
    }
  }

  Future<void> _saveCachedLyrics() async {
    if (_savingCachedLyrics) return;
    setState(() => _savingCachedLyrics = true);
    try {
      final outcome = await widget.controller.saveCachedLyrics();
      if (!mounted || outcome == null) return;
      await widget.controller.refreshLyricsCoverage();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            t('Saved {saved} lyrics files ({skipped} skipped)', {
              'saved': outcome.saved,
              'skipped': outcome.skipped,
            }),
          ),
          behavior: SnackBarBehavior.floating,
          width: 340,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _savingCachedLyrics = false);
      }
    }
  }

  Future<void> _shareLyrics() async {
    if (_sharingLyrics) return;
    setState(() => _sharingLyrics = true);
    try {
      await widget.controller.shareLyrics();
    } finally {
      if (mounted) {
        setState(() => _sharingLyrics = false);
      }
    }
  }

  Future<void> _copyToClipboard(String text, String feedback) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(feedback),
        behavior: SnackBarBehavior.floating,
        width: 280,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final snap = ctrl.snapshot;
    final folders = ctrl.folders;
    final missingFolders = ctrl.missingFolders;
    final eqGains = _gainsDraft ??
        List<double>.generate(
          10,
          (i) => i < snap.eqGainsDb.length ? snap.eqGainsDb[i] : 0.0,
        );
    final preamp = _preampDraft ?? snap.eqPreampDb;
    final crossfade = _crossfadeDraft ?? snap.crossfadeSeconds;

    final isAndroid = Platform.isAndroid;
    final disableAnim =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final hPad = isAndroid ? 16.0 : 24.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            hPad,
            widget.showTitle ? 16 : 8,
            hPad,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.showTitle) ...[
                Text(
                  t('Settings'),
                  style: AppTheme.displayStyle(
                    fontSize: 26,
                    color: AppTheme.editorialPaper,
                  ),
                ),
                const SizedBox(height: 14),
              ],
              DesktopHorizontalScroll(
                wheelScrollsHorizontally: true,
                showArrows: false,
                showScrollbar: false,
                builder: (context, catCtrl) => SingleChildScrollView(
                  controller: catCtrl,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final entry in const [
                        (SettingsCategory.general, 'General'),
                        (SettingsCategory.audio, 'Audio'),
                        (SettingsCategory.library, 'Library'),
                        (SettingsCategory.modules, 'Modules'),
                        (SettingsCategory.sync, 'Sync'),
                        (SettingsCategory.system, 'System'),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: _SettingsCategoryPill(
                            label: t(entry.$2),
                            selected: _category == entry.$1,
                            onTap: () => _selectCategory(entry.$1),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1, thickness: 1, color: AppTheme.hairline),
        Expanded(
          child: ClipRect(
            child: AnimatedSwitcher(
              duration: disableAnim
                  ? Duration.zero
                  : const Duration(milliseconds: 240),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                final isIncoming =
                    child.key == ValueKey<SettingsCategory>(_category);
                final dx = isIncoming
                    ? _categoryDirection * 0.06
                    : -_categoryDirection * 0.04;
                final slide = Tween<Offset>(
                  begin: Offset(dx, 0),
                  end: Offset.zero,
                ).animate(animation);
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: slide,
                    child: child,
                  ),
                );
              },
              child: KeyedSubtree(
                key: ValueKey<SettingsCategory>(_category),
                child: SmoothScrollWrapper(
                  builder: (context, scrollController) => Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 780),
                      child: ListView(
                        controller: scrollController,
                        padding: EdgeInsets.fromLTRB(
                          hPad,
                          16,
                          hPad,
                          isAndroid ? 136 : 36,
                        ),
                        children: [

        // Language Section
        if (_show(SettingsCategory.general)) ...[
        _SettingsSection(
          title: t('Language'),
          children: [
            _SettingRow(
              title: t('Language'),
              subtitle: t('Choose the interface language'),
              stackOnNarrow: true,
              trailing: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 'system', label: Text(t('System'))),
                  ButtonSegment(value: 'en', label: Text(t('English'))),
                  ButtonSegment(value: 'tr', label: Text(t('Türkçe'))),
                ],
                selected: {ctrl.language},
                onSelectionChanged: (sel) => ctrl.setLanguage(sel.first),
                style: ButtonStyle(
                  backgroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.selected)) {
                      return AppTheme.accentMuted;
                    }
                    return AppTheme.zinc950;
                  }),
                  foregroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.selected)) {
                      return AppTheme.accent500;
                    }
                    return AppTheme.zinc400;
                  }),
                  side: WidgetStateProperty.all(
                    const BorderSide(color: AppTheme.zinc800),
                  ),
                ),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Show audio format badges'),
              subtitle: t('Display small FLAC, OPUS, MP3 tags next to tracks'),
              trailing: Switch(
                value: ctrl.showFormatBadges,
                onChanged: ctrl.setShowFormatBadges,
              ),
            ),
          ],
        ),

        const SizedBox(height: 20),
        if (AndroidPlatformBridge.isAndroid) ...[
          _SettingsSection(
            title: t('App Icon'),
            subtitle: t('Choose the launcher icon style'),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final option in _kAppIconOptions)
                          _AppIconTile(
                            option: option,
                            selected: _appIcon == option.id,
                            busy: _switchingIcon,
                            onTap: () => _selectAppIcon(option.id),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      t('Your launcher may take a moment to refresh the icon.'),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.zinc500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
        ],
        if (!isAndroid) ...[
          _SettingsSection(
            title: t('Background & System Tray'),
            children: [
              _SettingRow(
                title: t('Keep running in system tray when closed'),
                subtitle: t(
                  'Closing the window hides NeoModern to the tray so music keeps playing in the background',
                ),
                trailing: Switch(
                  value: ctrl.closeToTray,
                  onChanged: ctrl.setCloseToTray,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
        ],
        ],

        // Library Folders Section
        if (_show(SettingsCategory.library)) ...[
        _SettingsSection(
          title: t('Library Folders'),
          subtitle: folders.length == 1
              ? t('{n} watched folder', {'n': folders.length})
              : t('{n} watched folders', {'n': folders.length}),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton.icon(
                onPressed: ctrl.isScanning || folders.isEmpty
                    ? null
                    : ctrl.rescanLibrary,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: ctrl.isScanning
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(AppIcons.refresh, size: 17),
                label: Text(ctrl.isScanning ? t('Scanning...') : t('Rescan')),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _pickAndAddFolder,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                ),
                icon: const Icon(Icons.create_new_folder_rounded, size: 17),
                label: Text(
                  t('Add Folder'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          children: [
            _SettingRow(
              title: t('Scan library on startup'),
              subtitle: t(
                'Automatically check watched folders for new tracks when opening NeoModern',
              ),
              trailing: Switch(
                value: ctrl.scanOnStartup,
                onChanged: ctrl.setScanOnStartup,
              ),
            ),
            const Divider(height: 1, color: AppTheme.zinc800),
            if (missingFolders.isNotEmpty)
              _MissingFoldersBanner(
                folders: missingFolders,
                onMoveFolder: _openMoveFolderDialog,
              ),
            if (ctrl.isScanning)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.accentMuted,
                  borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.accent500,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      t('Scanning library... {n} files processed',
                          {'n': ctrl.scannedCount}),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ],
                ),
              ),
            if (folders.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  t('No music folders added yet. Click "Add Folder" to scan local audio files.'),
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppTheme.zinc400,
                  ),
                ),
              )
            else
              for (var i = 0; i < folders.length; i++) ...[
                if (i > 0) const Divider(height: 1, color: AppTheme.zinc800),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      const Icon(
                        AppIcons.folder,
                        size: 18,
                        color: AppTheme.accent500,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          folders[i].path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppTheme.zinc100,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: t('Move folder'),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          AppIcons.folderMove,
                          size: 18,
                          color: AppTheme.zinc400,
                        ),
                        onPressed: () => _openMoveFolderDialog(folders[i]),
                      ),
                      IconButton(
                        tooltip: t('Remove folder'),
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          AppIcons.delete,
                          size: 18,
                          color: AppTheme.zinc400,
                        ),
                        onPressed: () => ctrl.removeFolder(folders[i].id),
                      ),
                    ],
                  ),
                ),
              ],
          ],
        ),

        const SizedBox(height: 20),

        // Library tools & playlist import
        _SettingsSection(
          title: t('Library tools'),
          children: [
            _SettingRow(
              title: t('Complete missing tags'),
              subtitle: t(
                'Scan albums and tracks with missing covers, years, or artist/album tags via MusicBrainz',
              ),
              trailing: OutlinedButton.icon(
                onPressed: () => showBatchMetadataDialog(
                  context,
                  controller: ctrl,
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.tag, size: 16),
                label: Text(t('Start scan')),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Audio fingerprinting (AcoustID)'),
              subtitle: ctrl.acoustidApiKey.isNotEmpty
                  ? t('Configured — identify untagged tracks by sound')
                  : t(
                      'Add a free AcoustID API key to identify untagged tracks by audio',
                    ),
              trailing: OutlinedButton.icon(
                onPressed: () => _showAcoustidKeyDialog(context, ctrl),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(Icons.graphic_eq_rounded, size: 16),
                label: Text(
                  ctrl.acoustidApiKey.isNotEmpty
                      ? t('Change key')
                      : t('Configure'),
                ),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Audio quality & duplicates'),
              subtitle: t(
                'Inspect audio quality scores and review or hide lower-quality duplicate tracks',
              ),
              trailing: OutlinedButton.icon(
                onPressed: () => showQualityDuplicatesView(
                  context: context,
                  controller: ctrl,
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.albums, size: 16),
                label: Text(t('Inspect')),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Trash'),
              subtitle: t(
                'Restore deleted tracks or permanently remove them from disk',
              ),
              trailing: OutlinedButton.icon(
                onPressed: () => showTrashDialog(
                  context: context,
                  controller: ctrl,
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.delete, size: 16),
                label: Text(t('Open')),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Export playlists & favorites (M3U)'),
              subtitle: t(
                'Export all playlists and Favorites as standard .m3u files for other players',
              ),
              trailing: OutlinedButton.icon(
                onPressed: () async {
                  final uri = await FilePicker.pickDirectory(
                    dialogTitle: t('Export playlists & favorites (M3U)'),
                  );
                  if (uri == null || !context.mounted) return;
                  final dirPath = uri.scheme == 'file' ? uri.toFilePath() : uri.path;
                  if (dirPath.isEmpty) return;
                  final count = await ctrl.exportAllPlaylistsM3u(dirPath);
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        count == null
                            ? (ctrl.lastError ?? t('Could not export playlists.'))
                            : count == 0
                                ? t('No playlists or favorites to export.')
                                : t(
                                    'Exported {n} M3U playlists',
                                    {'n': count.toString()},
                                  ),
                      ),
                    ),
                  );
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.upload, size: 16),
                label: Text(t('Export M3U')),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Offline stream cache'),
              subtitle: t(
                'Cache streamed tracks locally for offline listening or save them to your library',
              ),
              trailing: OutlinedButton.icon(
                onPressed: () => showStreamCacheView(
                  context: context,
                  controller: ctrl,
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.download, size: 16),
                label: Text(t('Manage')),
              ),
            ),
            const Divider(height: 22, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Import playlist (M3U / CSV)'),
              subtitle: t(
                'Import .m3u, .m3u8, Spotify/Exportify or YouTube Music CSV playlists matched to your local library',
              ),
              trailing: OutlinedButton.icon(
                onPressed: _importM3u,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.file, size: 16),
                label: Text(t('Import')),
              ),
            ),
          ],
        ),

        const SizedBox(height: 20),
        ],

        // Playback Section
        if (_show(SettingsCategory.audio)) ...[
        _SettingsSection(
          title: t('Playback'),
          children: [
            _SettingRow(
              title: t('ReplayGain'),
              subtitle: t('Normalize loudness using embedded ReplayGain tags'),
              stackOnNarrow: true,
              trailing: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 'off', label: Text(t('Off'))),
                  ButtonSegment(value: 'track', label: Text(t('Track'))),
                  ButtonSegment(value: 'album', label: Text(t('Album'))),
                ],
                selected: {snap.replaygain},
                onSelectionChanged: (sel) => ctrl.setReplaygain(sel.first),
                style: ButtonStyle(
                  backgroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.selected)) {
                      return AppTheme.accentMuted;
                    }
                    return AppTheme.zinc950;
                  }),
                  foregroundColor: WidgetStateProperty.resolveWith((states) {
                    if (states.contains(WidgetState.selected)) {
                      return AppTheme.accent500;
                    }
                    return AppTheme.zinc400;
                  }),
                  side: WidgetStateProperty.all(
                    const BorderSide(color: AppTheme.zinc800),
                  ),
                ),
              ),
            ),
            const Divider(height: 20, color: AppTheme.zinc800),
            _SettingRow(
              title: t('Gapless Playback'),
              subtitle: t('Seamless transitions between consecutive tracks'),
              trailing: Switch(
                value: snap.gapless,
                onChanged: ctrl.setGapless,
              ),
            ),
            if (Platform.isWindows) ...[
              const Divider(height: 20, color: AppTheme.zinc800),
              _SettingRow(
                title: t('WASAPI Exclusive Mode'),
                subtitle: t(
                    'Bypass Windows audio mixer for bit-perfect output (takes effect on next track)'),
                trailing: Switch(
                  value: snap.wasapiExclusive,
                  onChanged: ctrl.setWasapiExclusive,
                ),
              ),
            ],
            const Divider(height: 20, color: AppTheme.zinc800),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t('Crossfade'),
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: AppTheme.zinc100,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            t('Smoothly blend into the next local track'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.zinc400,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      crossfade <= 0
                          ? t('Off')
                          : '${crossfade.toStringAsFixed(1)} s',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.accent500,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: crossfade.clamp(0.0, 12.0),
                  min: 0,
                  max: 12,
                  divisions: 24,
                  onChanged: (v) => setState(() => _crossfadeDraft = v),
                  onChangeEnd: (v) async {
                    setState(() => _crossfadeDraft = null);
                    await ctrl.setCrossfade(v);
                  },
                ),
              ],
            ),
            const Divider(height: 20, color: AppTheme.zinc800),
            Builder(
              builder: (context) {
                final speed = (_speedDraft ?? snap.playbackSpeed).clamp(0.5, 2.0);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                t('Playback speed'),
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                t('Adjust playback tempo with pitch preservation'),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          '${speed.toStringAsFixed(2)}×',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accent500,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: speed,
                      min: 0.5,
                      max: 2.0,
                      divisions: 30,
                      onChanged: (v) => setState(() => _speedDraft = v),
                      onChangeEnd: (v) async {
                        setState(() => _speedDraft = null);
                        await ctrl.setPlaybackSpeed(v);
                      },
                    ),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final preset in const [0.75, 1.0, 1.25, 1.5, 2.0])
                          ChoiceChip(
                            label: Text('$preset×'),
                            selected: (speed - preset).abs() < 0.02,
                            onSelected: (_) async {
                              setState(() => _speedDraft = null);
                              await ctrl.setPlaybackSpeed(preset);
                            },
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
            if (!isAndroid) ...[
              const Divider(height: 20, color: AppTheme.zinc800),
              _SettingRow(
                title: t('Audio output device'),
                subtitle: t('Choose which speaker, headphones, or DAC receives audio'),
                stackOnNarrow: true,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: _audioDevices.any((d) => d.name == snap.audioDevice)
                            ? snap.audioDevice
                            : 'auto',
                        dropdownColor: AppTheme.zinc900,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AppTheme.zinc100,
                        ),
                        items: [
                          if (!_audioDevices.any((d) => d.name == 'auto'))
                            DropdownMenuItem(
                              value: 'auto',
                              child: Text(
                                t('System default'),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          for (final d in _audioDevices)
                            DropdownMenuItem(
                              value: d.name,
                              child: Text(
                                d.name == 'auto'
                                    ? t('System default')
                                    : (d.description.isNotEmpty ? d.description : d.name),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            unawaited(ctrl.setAudioDevice(v));
                          }
                        },
                      ),
                    ),
                    IconButton(
                      tooltip: t('Refresh devices'),
                      icon: _loadingAudioDevices
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(AppIcons.refresh, size: 16, color: AppTheme.zinc400),
                      onPressed: _loadingAudioDevices ? null : _loadAudioDevices,
                    ),
                  ],
                ),
              ),
            ],
            const Divider(height: 20, color: AppTheme.zinc800),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t('Sleep Timer'),
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: AppTheme.zinc100,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            t('Automatically fade out and pause playback'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.zinc400,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (snap.sleepEndOfTrack || snap.sleepEndsAt != null)
                      Text(
                        snap.sleepEndOfTrack
                            ? t('Active: End of track')
                            : _formatSleepRemaining(snap.sleepEndsAt!),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.accent500,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _SleepChip(
                      label: t('Off'),
                      selected:
                          !snap.sleepEndOfTrack && snap.sleepEndsAt == null,
                      onTap: () => ctrl.setSleepTimer(),
                    ),
                    for (final mins in [15, 30, 45, 60])
                      _SleepChip(
                        label: t('{n} min', {'n': mins}),
                        selected: false,
                        onTap: () =>
                            ctrl.setSleepTimer(minutes: mins.toDouble()),
                      ),
                    _SleepChip(
                      label: t('End of Track'),
                      selected: snap.sleepEndOfTrack,
                      onTap: () => ctrl.setSleepTimer(endOfTrack: true),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),

        const SizedBox(height: 20),

        // 10-Band Equalizer Section
        _SettingsSection(
          title: t('10-Band Equalizer'),
          subtitle: snap.eqEnabled ? t('Active') : t('Disabled'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: () {
                  setState(() {
                    _preampDraft = null;
                    _gainsDraft = null;
                  });
                  ctrl.setEqualizer(
                    enabled: snap.eqEnabled,
                    preampDb: 0.0,
                    gainsDb: List<double>.filled(10, 0.0),
                  );
                },
                child: Text(t('Reset Flat')),
              ),
              const SizedBox(width: 6),
              Switch(
                value: snap.eqEnabled,
                onChanged: (enabled) => ctrl.setEqualizer(
                  enabled: enabled,
                  preampDb: preamp,
                  gainsDb: eqGains,
                ),
              ),
            ],
          ),
          children: [
            Row(
              children: [
                SizedBox(
                  width: 84,
                  child: Text(
                    t('Preamp'),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: preamp.clamp(-12.0, 12.0),
                    min: -12,
                    max: 12,
                    divisions: 48,
                    onChanged: (v) => setState(() => _preampDraft = v),
                    onChangeEnd: (v) async {
                      setState(() => _preampDraft = null);
                      await ctrl.setEqualizer(
                        enabled: snap.eqEnabled,
                        preampDb: v,
                        gainsDb: eqGains,
                      );
                    },
                  ),
                ),
                SizedBox(
                  width: 60,
                  child: Text(
                    '${preamp >= 0 ? '+' : ''}${preamp.toStringAsFixed(1)} dB',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.zinc400,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 196,
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: math.max(constraints.maxWidth, 440),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        for (var i = 0; i < 10; i++)
                          Expanded(
                            child: Column(
                              children: [
                                Text(
                                  '${eqGains[i] >= 0 ? '+' : ''}${eqGains[i].toStringAsFixed(1)}',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    color: AppTheme.zinc500,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: RotatedBox(
                                    quarterTurns: 3,
                                    child: Slider(
                                      value: eqGains[i].clamp(-12.0, 12.0),
                                      min: -12,
                                      max: 12,
                                      divisions: 48,
                                      onChanged: (v) {
                                        final next = List<double>.from(eqGains);
                                        next[i] = v;
                                        setState(() => _gainsDraft = next);
                                      },
                                      onChangeEnd: (v) async {
                                        final next = List<double>.from(eqGains);
                                        next[i] = v;
                                        setState(() => _gainsDraft = null);
                                        await ctrl.setEqualizer(
                                          enabled: snap.eqEnabled,
                                          preampDb: preamp,
                                          gainsDb: next,
                                        );
                                      },
                                    ),
                                  ),
                                ),
                                Text(
                                  _bandLabels[i],
                                  maxLines: 1,
                                  softWrap: false,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),

        const SizedBox(height: 20),
        ],

        if (_show(SettingsCategory.general)) ...[
          _buildNetworkAndPrivacySection(ctrl),
          const SizedBox(height: 20),
        ],

        if (!isAndroid && _show(SettingsCategory.library)) ...[
          _buildOnlineAndDownloadsSection(ctrl),
          const SizedBox(height: 20),
        ],

        if (_show(SettingsCategory.library)) ...[
          _buildArtistInfoSection(ctrl),
          const SizedBox(height: 20),
          _buildMetadataEnrichSection(ctrl),
          const SizedBox(height: 20),
          _buildLyricsSection(ctrl),
          const SizedBox(height: 20),
        ],

        if (_show(SettingsCategory.system)) ...[
          _buildUpdatesSection(ctrl),
          const SizedBox(height: 20),
          _buildDiagnosticsSection(ctrl),
          const SizedBox(height: 20),
          BackupSettingsSection(controller: widget.controller),
          const SizedBox(height: 20),
        ],

        if (_show(SettingsCategory.sync)) ...[
          SyncSettingsSection(controller: ctrl),
          const SizedBox(height: 20),
        ],

        if (_show(SettingsCategory.modules)) ...[
          ModulesSettingsSection(controller: ctrl),
        ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNetworkAndPrivacySection(PlayerController ctrl) {
    final net = ctrl.netSettings;
    final offline = net?.offlineMode ?? ctrl.offlineMode;

    return _SettingsSection(
      title: t('Network & Privacy'),
      subtitle: offline
          ? t('Offline mode active — all external requests blocked')
          : t('Master switch for all outbound network traffic'),
      children: [
        _SettingRow(
          title: t('Offline Mode'),
          subtitle: t(
              'Block all network requests (online search, lyrics, metadata, and updates)'),
          trailing: Switch(
            value: offline,
            onChanged: ctrl.setOfflineMode,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          t('Individual network features (Lyrics, Metadata, External Sources, Updates) can be toggled in the Modules tab.'),
          style: const TextStyle(
            fontSize: 12,
            color: AppTheme.zinc500,
          ),
        ),
      ],
    );
  }

  Widget _buildOnlineAndDownloadsSection(PlayerController ctrl) {
    final status = ctrl.onlineStatus;
    final downloads = ctrl.downloads;
    final hasFinishedDownloads = downloads.any(
      (j) =>
          j.state == 'done' || j.state == 'failed' || j.state == 'cancelled',
    );

    return _SettingsSection(
      title: t('Online Search & Downloads'),
      subtitle: t('Manage yt-dlp, ffmpeg, download folder, and active transfers'),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _ToolBadge(
              label: status?.ytdlpVersion != null &&
                      status!.ytdlpVersion!.isNotEmpty
                  ? 'yt-dlp (${status.ytdlpVersion})'
                  : 'yt-dlp',
              available: status?.ytdlpAvailable ?? false,
              managed: status?.managedYtdlp ?? false,
            ),
            _ToolBadge(
              label: 'ffmpeg',
              available: status?.ffmpegAvailable ?? false,
              managed: status?.managedFfmpeg ?? false,
            ),
          ],
        ),
        const Divider(height: 22, color: AppTheme.zinc800),
        _SettingRow(
          title: t('Download Folder'),
          subtitle: status?.downloadDir.isNotEmpty == true
              ? status!.downloadDir
              : t('Default music downloads folder'),
          stackOnNarrow: true,
          trailing: OutlinedButton.icon(
            onPressed: _pickDownloadDir,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.zinc100,
              side: const BorderSide(color: AppTheme.zinc800),
            ),
            icon: const Icon(AppIcons.folderOpen, size: 16),
            label: Text(t('Choose...')),
          ),
        ),
        const Divider(height: 20, color: AppTheme.zinc800),
        _SettingRow(
          title: t('Auto-process downloads'),
          subtitle: t(
            'Automatically clean titles, complete missing tags & covers (85%+ match), and pre-fetch lyrics after downloading',
          ),
          trailing: Switch(
            value: ctrl.autoProcessDownloads,
            onChanged: ctrl.setAutoProcessDownloads,
          ),
        ),
        const Divider(height: 20, color: AppTheme.zinc800),
        _SettingRow(
          title: t('Organize downloads into Artist/Album folders'),
          subtitle: t(
            'Moves newly downloaded tracks that matched with high confidence into Artist/Album (Year) folders inside the library. Existing files are never overwritten.',
          ),
          trailing: Switch(
            value: ctrl.autoOrganizeDownloads,
            onChanged: ctrl.autoProcessDownloads
                ? ctrl.setAutoOrganizeDownloads
                : null,
          ),
        ),
        const Divider(height: 20, color: AppTheme.zinc800),
        _SettingRow(
          title: t('Custom yt-dlp Path'),
          subtitle: status?.ytdlpPath?.isNotEmpty == true
              ? status!.ytdlpPath!
              : t('Manual executable path (optional)'),
          stackOnNarrow: true,
          trailing: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (status?.ytdlpPath?.isNotEmpty == true)
                TextButton(
                  onPressed: () => ctrl.setOnlineYtdlpPath(null),
                  child: Text(t('Clear')),
                ),
              OutlinedButton.icon(
                onPressed: _pickYtdlpPath,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.zinc100,
                  side: const BorderSide(color: AppTheme.zinc800),
                ),
                icon: const Icon(AppIcons.terminal, size: 16),
                label: Text(t('Browse...')),
              ),
            ],
          ),
        ),
        const Divider(height: 22, color: AppTheme.zinc800),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            Text(
              t('Downloads ({n})', {'n': downloads.length}),
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: AppTheme.zinc100,
              ),
            ),
            if (hasFinishedDownloads)
              TextButton.icon(
                onPressed: ctrl.clearFinishedDownloads,
                icon: const Icon(Icons.clear_all_rounded, size: 16),
                label: Text(t('Clear finished')),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (downloads.isEmpty)
          Text(
            t('No active or recent downloads.'),
            style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc500),
          )
        else
          for (var i = 0; i < downloads.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _DownloadJobCard(
              job: downloads[i],
              onCancel: () => ctrl.cancelDownload(downloads[i].id),
            ),
          ],
      ],
    );
  }

  Widget _buildArtistInfoSection(PlayerController ctrl) {
    final progress = ctrl.artistScanProgress;
    final running = progress?.running ?? false;
    final done = progress?.done ?? 0;
    final total = progress?.total ?? 0;
    final fraction =
        running && total > 0 ? (done / total).clamp(0.0, 1.0) : null;

    return _SettingsSection(
      title: t('Artist Info'),
      subtitle: t('Fetch biographies and artist artwork for your library'),
      trailing: running
          ? OutlinedButton.icon(
              onPressed: ctrl.cancelArtistEnrich,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.danger,
                side: const BorderSide(color: AppTheme.zinc800),
              ),
              icon: const Icon(AppIcons.close, size: 16),
              label: Text(t('Cancel')),
            )
          : OutlinedButton.icon(
              onPressed: ctrl.enrichAllArtists,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.zinc100,
                side: const BorderSide(color: AppTheme.zinc800),
              ),
              icon: const Icon(Icons.auto_awesome_rounded, size: 16),
              label: Text(t('Enrich all artists')),
            ),
      children: [
        if (running) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  progress?.current?.isNotEmpty == true
                      ? t('Enriching {artist}...', {'artist': progress!.current!})
                      : t('Enriching artists...'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.zinc100,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$done / $total',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.accent500,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: fraction,
            backgroundColor: AppTheme.zinc950,
            color: AppTheme.accent500,
          ),
        ] else if (progress != null &&
            (progress.error != null ||
                progress.cancelled ||
                progress.updated > 0)) ...[
          Text(
            progress.error != null
                ? progress.error!
                : progress.cancelled
                    ? t('Artist enrichment cancelled ({done}/{total}).', {
                        'done': progress.done,
                        'total': progress.total,
                      })
                    : t('Updated {n} artists.', {'n': progress.updated}),
            style: TextStyle(
              fontSize: 12.5,
              color: progress.error != null
                  ? AppTheme.danger
                  : AppTheme.zinc400,
            ),
          ),
        ] else
          Text(
            t('Scan all library artists to populate missing biographies and images.'),
            style: const TextStyle(
              fontSize: 12.5,
              color: AppTheme.zinc400,
            ),
          ),
      ],
    );
  }

  Widget _buildMetadataEnrichSection(PlayerController ctrl) {
    return ValueListenableBuilder<UiMetadataEnrichStatus?>(
      valueListenable: ctrl.metadataEnrichNotifier,
      builder: (context, progress, _) {
        final running = progress?.running ?? false;
        final done = progress?.done ?? 0;
        final total = progress?.total ?? 0;
        final fraction =
            running && total > 0 ? (done / total).clamp(0.0, 1.0) : null;

        return _SettingsSection(
          title: t('Complete missing metadata'),
          subtitle: t(
            'Fills missing genre, year, track number and album artwork from the iTunes/Deezer catalogs with high-confidence (85%+) matches',
          ),
          trailing: running
              ? OutlinedButton.icon(
                  onPressed: ctrl.cancelMetadataEnrich,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.danger,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  icon: const Icon(AppIcons.close, size: 16),
                  label: Text(t('Cancel')),
                )
              : OutlinedButton.icon(
                  onPressed: ctrl.startMetadataEnrich,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.zinc100,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                  label: Text(t('Complete missing metadata')),
                ),
          children: [
            if (running) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      t('Completing metadata...'),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.zinc100,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$done / $total',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.accent500,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: fraction,
                backgroundColor: AppTheme.zinc950,
                color: AppTheme.accent500,
              ),
            ] else if (progress != null &&
                (progress.error != null || progress.updated > 0)) ...[
              Text(
                progress.error != null
                    ? progress.error!
                    : t('Updated {n} tracks.', {'n': progress.updated}),
                style: TextStyle(
                  fontSize: 12.5,
                  color: progress.error != null
                      ? AppTheme.danger
                      : AppTheme.zinc400,
                ),
              ),
            ] else
              Text(
                t(
                  'Matches only high-confidence (85%+) catalog results; applied changes are kept in tag history.',
                ),
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AppTheme.zinc400,
                ),
              ),
          ],
        );
      },
    );
  }
  Widget _buildLyricsSection(PlayerController ctrl) {
    final net = ctrl.netSettings;
    final rawSaveMode = net?.lyricsSave ?? 'off';
    final saveMode = const {'off', 'sidecar', 'embed'}.contains(rawSaveMode)
        ? rawSaveMode
        : 'off';
    final coverage = ctrl.lyricsCoverage;
    final shareStatus = ctrl.lyricsShareStatus;
    final currentTrack = ctrl.snapshot.current;
    final sharingBusy = _sharingLyrics || shareStatus?.reason == 'busy';

    return _SettingsSection(
      title: t('Lyrics'),
      subtitle: t('Auto-save, library coverage, offline export, and LRCLIB sharing'),
      trailing: IconButton(
        tooltip: t('Refresh'),
        visualDensity: VisualDensity.compact,
        icon: const Icon(
          AppIcons.refresh,
          size: 18,
          color: AppTheme.zinc400,
        ),
        onPressed: () {
          unawaited(ctrl.refreshLyricsCoverage());
          unawaited(ctrl.refreshLyricsShareStatus());
        },
      ),
      children: [
        _SettingRow(
          title: t('Auto-Save Fetched Lyrics'),
          subtitle: t('Store online lyrics alongside audio files or in tags'),
          stackOnNarrow: true,
          trailing: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 'off', label: Text(t('Off'))),
              ButtonSegment(value: 'sidecar', label: Text(t('Sidecar'))),
              ButtonSegment(value: 'embed', label: Text(t('Embedded'))),
            ],
            selected: {saveMode},
            onSelectionChanged: (sel) => ctrl.setLyricsSaveMode(sel.first),
            style: _segmentedButtonStyle(),
          ),
        ),
        const Divider(height: 20, color: AppTheme.zinc800),
        if (coverage == null)
          Text(
            t('Loading lyrics coverage...'),
            style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc500),
          )
        else
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              _CoverageChip(
                label: t('With lyrics'),
                count: coverage.withLyrics.toString(),
                accent: true,
              ),
              _CoverageChip(
                label: t('Without lyrics'),
                count: coverage.withoutLyrics.toString(),
              ),
              _CoverageChip(
                label: t('Unchecked'),
                count: coverage.unchecked.toString(),
              ),
            ],
          ),
        const Divider(height: 22, color: AppTheme.zinc800),
        _SettingRow(
          title: t('Save Cached Lyrics to Files'),
          subtitle: t(
              'Write cached lyrics to sidecar .lrc files or audio tags according to your save mode'),
          stackOnNarrow: true,
          trailing: OutlinedButton.icon(
            onPressed: _savingCachedLyrics ? null : _saveCachedLyrics,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppTheme.zinc100,
              side: const BorderSide(color: AppTheme.zinc800),
            ),
            icon: _savingCachedLyrics
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(AppIcons.save, size: 16),
            label: Text(
              _savingCachedLyrics
                  ? t('Saving...')
                  : t('Save cached lyrics to files'),
            ),
          ),
        ),
        const Divider(height: 20, color: AppTheme.zinc800),
        _SettingRow(
          title: t('Share Lyrics to LRCLIB'),
          subtitle: _describeShareStatus(currentTrack, shareStatus),
          stackOnNarrow: true,
          trailing: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (sharingBusy)
                OutlinedButton(
                  onPressed: ctrl.cancelLyricsShare,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.danger,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  child: Text(t('Cancel')),
                ),
              FilledButton.icon(
                onPressed: sharingBusy || shareStatus?.available != true
                    ? null
                    : _shareLyrics,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.accent500,
                  foregroundColor: AppTheme.zinc950,
                ),
                icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                label: Text(
                  sharingBusy
                      ? t('Sharing...')
                      : t('Share lyrics to LRCLIB'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _describeShareStatus(
    UiTrackInfo? currentTrack,
    UiLyricsShareStatus? status,
  ) {
    if (status?.outcome == 'published') {
      return t('Published current track lyrics to LRCLIB.');
    }
    if (status?.outcome == 'cancelled') {
      return t('Sharing cancelled.');
    }
    if (currentTrack == null) {
      return t('Play a local track with local lyrics to share it with LRCLIB.');
    }
    if (status == null) {
      return currentTrack.title;
    }
    if (status.available) {
      return t('Ready to share "{title}" to LRCLIB.', {
        'title': currentTrack.title,
      });
    }
    return switch (status.reason) {
      'noLocalLyrics' => t('No local lyrics found for "{title}".', {
          'title': currentTrack.title,
        }),
      'needsMetadata' =>
        t('Track needs title, artist, album, and duration metadata to share.'),
      'onLrclib' => t('Lyrics for "{title}" are already on LRCLIB.', {
          'title': currentTrack.title,
        }),
      'otherSource' => t('Only local .lrc or embedded lyrics can be shared.'),
      'offline' => t('Network access for lyrics is currently disabled.'),
      'busy' => t('Sharing lyrics to LRCLIB...'),
      _ => currentTrack.title,
    };
  }

  Widget _buildDiagnosticsSection(PlayerController ctrl) {
    return _SettingsSection(
      title: t('Diagnostics & Problem Report'),
      subtitle: t('Collect app info, settings, and recent logs with home paths hidden'),
      trailing: OutlinedButton.icon(
        onPressed: () => showProblemReportDialog(context, ctrl),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppTheme.zinc100,
          side: const BorderSide(color: AppTheme.zinc800),
        ),
        icon: const Icon(AppIcons.bug, size: 16),
        label: Text(t('Report a Problem')),
      ),
      children: [
        Text(
          t('Generates a redacted plain-text report you can copy, save, or attach to a GitHub issue.'),
          style: const TextStyle(
            fontSize: 12.5,
            color: AppTheme.zinc400,
          ),
        ),
      ],
    );
  }

  Widget _buildUpdatesSection(PlayerController ctrl) {
    final info = ctrl.updateInfo;
    final checking = ctrl.checkingUpdate;
    final downloading = ctrl.downloadingUpdate;
    final downloaded = ctrl.downloadedUpdatePath != null;
    final updateError = ctrl.updateError;
    final updateNotice = ctrl.updateNotice;
    final fraction = ctrl.updateDownloadFraction;

    return _SettingsSection(
      title: t('Updates'),
      subtitle: info != null
          ? t('Current version: {v}', {'v': info.currentVersion})
          : Flatpak.isActive
              ? t('Updates are delivered through Flathub.')
              : t('Check GitHub releases for a newer version of NeoModern'),
      trailing: OutlinedButton.icon(
        onPressed: (checking || downloading) ? null : ctrl.checkForUpdate,
        style: OutlinedButton.styleFrom(
          foregroundColor: AppTheme.zinc100,
          side: const BorderSide(color: AppTheme.zinc800),
        ),
        icon: checking
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(AppIcons.download, size: 16),
        label: Text(checking ? t('Checking...') : t('Check for updates')),
      ),
      children: [
        if (Flatpak.isActive && info != null) ...[
          Text(
            t('Updates are delivered through Flathub.'),
            style: const TextStyle(
              fontSize: 12.5,
              color: AppTheme.zinc400,
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (info == null)
          Text(
            t('Click "Check for updates" to verify whether a new version is available.'),
            style: const TextStyle(
              fontSize: 12.5,
              color: AppTheme.zinc400,
            ),
          )
        else ...[
          Row(
            children: [
              Icon(
                info.updateAvailable
                    ? Icons.new_releases_rounded
                    : AppIcons.saveChecked,
                size: 18,
                color: info.updateAvailable
                    ? AppTheme.accent500
                    : AppTheme.statusOk,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  info.updateAvailable
                      ? t('Update available: {latest} (current {current})', {
                          'latest': info.version ?? t('new version'),
                          'current': info.currentVersion,
                        })
                      : t('You are up to date ({v}).', {
                          'v': info.currentVersion,
                        }),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: AppTheme.zinc100,
                  ),
                ),
              ),
              if (info.updateAvailable && info.installable) ...[
                const SizedBox(width: 10),
                FilledButton(
                  onPressed:
                      downloading ? null : ctrl.downloadAndInstallUpdate,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent500,
                    foregroundColor: AppTheme.zinc950,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    downloading
                        ? t('Downloading update...')
                        : downloaded
                            ? t('Install')
                            : t('Download & Install'),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ] else if (info.updateAvailable && Flatpak.isActive) ...[
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: ctrl.openFlathubPage,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.zinc100,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  child: Text(t('Open Flathub')),
                ),
              ] else if (info.updateAvailable &&
                  info.url != null &&
                  info.url!.isNotEmpty) ...[
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: ctrl.openUpdateReleasePage,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.zinc100,
                    side: const BorderSide(color: AppTheme.zinc800),
                  ),
                  child: Text(t('View Release')),
                ),
              ],
            ],
          ),
          if (downloading) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 4,
                backgroundColor: AppTheme.zinc950,
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppTheme.accent500,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              t('Downloading {progress}', {
                'progress': formatUpdateBytes(
                  ctrl.updateDownloadReceived,
                  ctrl.updateDownloadTotal,
                ),
              }),
              style: AppTheme.monoStyle(
                fontSize: 11.5,
                color: AppTheme.zinc400,
              ),
            ),
          ],
          if (updateNotice != null) ...[
            const SizedBox(height: 8),
            Text(
              t(updateNotice),
              style: const TextStyle(
                fontSize: 12.5,
                color: AppTheme.zinc400,
              ),
            ),
          ],
          if (updateError != null) ...[
            const SizedBox(height: 8),
            Text(
              updateError,
              style: const TextStyle(
                fontSize: 12.5,
                color: AppTheme.danger,
              ),
            ),
          ],
          if (info.url != null && info.url!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.zinc950,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: AppTheme.zinc800),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      info.url!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.accent500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: t('Copy URL'),
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      AppIcons.copy,
                      size: 16,
                      color: AppTheme.zinc400,
                    ),
                    onPressed: () =>
                        _copyToClipboard(info.url!, t('Release URL copied')),
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  ButtonStyle _segmentedButtonStyle() {
    return ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return AppTheme.accentMuted;
        }
        return AppTheme.zinc950;
      }),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return AppTheme.accent500;
        }
        return AppTheme.zinc400;
      }),
      side: WidgetStateProperty.all(
        const BorderSide(color: AppTheme.zinc800),
      ),
    );
  }

  String _formatSleepRemaining(Object endsAt) {
    final ms = (endsAt as dynamic).toInt() as int;
    final rem = DateTime.fromMillisecondsSinceEpoch(ms)
        .difference(DateTime.now());
    if (rem.isNegative) return 'Ending soon';
    final mins = rem.inMinutes;
    final secs = rem.inSeconds % 60;
    return '${mins}m ${secs.toString().padLeft(2, '0')}s left';
  }
}

class _SettingsCategoryPill extends StatefulWidget {
  const _SettingsCategoryPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SettingsCategoryPill> createState() => _SettingsCategoryPillState();
}

class _SettingsCategoryPillState extends State<_SettingsCategoryPill> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final disableAnim =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final dur = disableAnim
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return GestureDetector(
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) {
        setState(() => _pressed = false);
        widget.onTap();
      },
      onTapCancel: () => setState(() => _pressed = false),
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: disableAnim
            ? Duration.zero
            : const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: AnimatedContainer(
          duration: dur,
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: widget.selected ? AppTheme.accent500 : AppTheme.zinc900,
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(
              color: widget.selected ? AppTheme.accent500 : AppTheme.hairline,
            ),
          ),
          child: AnimatedDefaultTextStyle(
            duration: dur,
            curve: Curves.easeOutCubic,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
              color: widget.selected ? AppTheme.zinc950 : AppTheme.zinc200,
            ),
            child: Text(widget.label),
          ),
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(color: AppTheme.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final titleColumn = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppTheme.displayStyle(
                      fontSize: 19,
                      color: AppTheme.editorialPaper,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.zinc400,
                      ),
                    ),
                ],
              );

              if (trailing == null) {
                return titleColumn;
              }
              if (constraints.maxWidth < 460 && trailing is! Switch) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    titleColumn,
                    const SizedBox(height: 10),
                    trailing!,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: titleColumn),
                  const SizedBox(width: 12),
                  trailing!,
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({
    required this.title,
    required this.subtitle,
    required this.trailing,
    this.stackOnNarrow = false,
  });

  final String title;
  final String subtitle;
  final Widget trailing;
  final bool stackOnNarrow;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelColumn = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: AppTheme.zinc100,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.zinc400,
              ),
            ),
          ],
        );

        final shouldStack =
            constraints.maxWidth < 460 && (stackOnNarrow || trailing is! Switch);
        if (shouldStack) {
          final stackedTrailing = trailing is SegmentedButton
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: trailing,
                )
              : trailing;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              labelColumn,
              const SizedBox(height: 10),
              stackedTrailing,
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: labelColumn),
            const SizedBox(width: 16),
            trailing,
          ],
        );
      },
    );
  }
}

class _ToolBadge extends StatelessWidget {
  const _ToolBadge({
    required this.label,
    required this.available,
    required this.managed,
  });

  final String label;
  final bool available;
  final bool managed;

  @override
  Widget build(BuildContext context) {
    final color = available ? AppTheme.statusOk : AppTheme.zinc500;
    final suffix = available
        ? (managed ? ' · ${t('managed')}' : ' · ${t('ready')}')
        : ' · ${t('missing')}';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppTheme.zinc950,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(
          color: available
              ? AppTheme.statusOk.withAlpha(110)
              : AppTheme.zinc800,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            available
                ? AppIcons.saveChecked
                : AppIcons.error,
            size: 14,
            color: color,
          ),
          const SizedBox(width: 6),
          Text(
            '$label$suffix',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: available ? AppTheme.zinc100 : AppTheme.zinc400,
            ),
          ),
        ],
      ),
    );
  }
}

class _DownloadJobCard extends StatelessWidget {
  const _DownloadJobCard({
    required this.job,
    required this.onCancel,
  });

  final UiDownloadJob job;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final isActive = job.state == 'queued' || job.state == 'downloading';
    final total = job.totalTracks;
    final fraction =
        total > 0 ? (job.doneTracks / total).clamp(0.0, 1.0) : null;
    final stateColor = switch (job.state) {
      'done' => AppTheme.statusOk,
      'failed' => AppTheme.danger,
      'cancelled' => AppTheme.zinc500,
      _ => AppTheme.accent500,
    };

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.zinc950,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(color: AppTheme.zinc800),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    if (job.artist.isNotEmpty)
                      Text(
                        job.artist,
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
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppTheme.zinc900,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  total > 1
                      ? '${job.state} (${job.doneTracks}/$total)'
                      : job.state,
                  style: TextStyle(
                    fontSize: 11,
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
              const SizedBox(height: 4),
              Text(
                job.currentTrack!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppTheme.zinc500,
                ),
              ),
            ],
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: job.state == 'downloading' && total > 1 ? fraction : null,
              backgroundColor: AppTheme.zinc900,
              color: AppTheme.accent500,
            ),
          ] else if (job.state == 'failed' &&
              job.error != null &&
              job.error!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              job.error!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, color: AppTheme.danger),
            ),
          ],
        ],
      ),
    );
  }
}

class _CoverageChip extends StatelessWidget {
  const _CoverageChip({
    required this.label,
    required this.count,
    this.accent = false,
  });

  final String label;
  final String count;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.zinc950,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(
          color: accent ? AppTheme.accent500.withAlpha(90) : AppTheme.zinc800,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            count,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: accent ? AppTheme.accent500 : AppTheme.zinc100,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.zinc400,
            ),
          ),
        ],
      ),
    );
  }
}

class _SleepChip extends StatelessWidget {
  const _SleepChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      selectedColor: AppTheme.accentMuted,
      backgroundColor: AppTheme.zinc950,
      side: BorderSide(
        color: selected ? AppTheme.accent500 : AppTheme.zinc800,
      ),
      labelStyle: TextStyle(
        fontSize: 12.5,
        color: selected ? AppTheme.accent500 : AppTheme.zinc100,
      ),
    );
  }
}

class _MissingFoldersBanner extends StatelessWidget {
  const _MissingFoldersBanner({
    required this.folders,
    required this.onMoveFolder,
  });

  final List<UiFolderInfo> folders;
  final ValueChanged<UiFolderInfo> onMoveFolder;

  @override
  Widget build(BuildContext context) {
    const amber = AppTheme.statusWarn;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: amber.withAlpha(22),
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        border: Border.all(color: amber.withAlpha(90)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                AppIcons.warning,
                size: 17,
                color: amber,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  t('Music folders not found'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.zinc100,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            t(
              'One or more watched folders could not be found on disk. Move a folder to update its path without losing your stats or playlists.',
            ),
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.zinc400,
            ),
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < folders.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    folders[i].path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppTheme.zinc100,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: () => onMoveFolder(folders[i]),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: amber,
                    side: BorderSide(color: amber.withAlpha(110)),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(AppIcons.folderMove, size: 15),
                  label: Text(t('Move folder…')),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _AppIconOption {
  const _AppIconOption({
    required this.id,
    required this.label,
    required this.background,
    required this.arch,
    required this.needle,
  });

  final String id;
  final String label;
  final Color background;
  final Color arch;
  final Color needle;
}

const List<_AppIconOption> _kAppIconOptions = [
  _AppIconOption(
    id: 'default',
    label: 'REC',
    background: AppTheme.editorialInk,
    arch: AppTheme.editorialPaper,
    needle: AppTheme.signalRec,
  ),
  _AppIconOption(
    id: 'paper',
    label: 'Light',
    background: AppTheme.editorialPaper,
    arch: AppTheme.editorialInk,
    needle: AppTheme.signalRec,
  ),
  _AppIconOption(
    id: 'mono',
    label: 'Mono',
    background: AppTheme.editorialInk,
    arch: AppTheme.editorialPaper,
    needle: AppTheme.editorialPaper,
  ),
];

class _AppIconTile extends StatelessWidget {
  const _AppIconTile({
    required this.option,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final _AppIconOption option;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: ValueKey('app_icon_option_${option.id}'),
      onTap: busy ? null : onTap,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 140),
        opacity: busy && !selected ? 0.55 : 1.0,
        child: SizedBox(
          width: 68,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: option.background,
                  borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  border: Border.all(
                    color: selected
                        ? AppTheme.accent500
                        : AppTheme.hairlineStrong,
                    width: selected ? 2 : 1,
                  ),
                ),
                alignment: Alignment.center,
                child: NeoModernLogo(
                  size: 26,
                  color: option.arch,
                  accentColor: option.needle,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                t(option.label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppTheme.accent400 : AppTheme.zinc400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
