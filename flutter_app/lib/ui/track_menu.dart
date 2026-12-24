import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/tag_editor_dialog.dart';
import 'package:neomodern/ui/track_metadata_match_dialog.dart';

class StarFavoriteButton extends StatelessWidget {
  const StarFavoriteButton({
    super.key,
    required this.isFavorite,
    required this.onPressed,
    this.size = 18,
    this.tooltip,
  });

  final bool isFavorite;
  final VoidCallback? onPressed;
  final double size;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip ??
          (isFavorite ? t('Remove from Favorites') : t('Add to Favorites')),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      icon: Icon(
        isFavorite ? Icons.star_rounded : AppIcons.star,
        size: size,
        color: isFavorite ? AppTheme.accent500 : AppTheme.zinc500,
      ),
      onPressed: onPressed,
    );
  }
}

class HoverLinkText extends StatefulWidget {
  const HoverLinkText({
    super.key,
    required this.text,
    this.onTap,
    this.style,
    this.maxLines = 1,
  });

  final String text;
  final VoidCallback? onTap;
  final TextStyle? style;
  final int maxLines;

  @override
  State<HoverLinkText> createState() => _HoverLinkTextState();
}

class _HoverLinkTextState extends State<HoverLinkText> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final baseStyle = widget.style ??
        const TextStyle(fontSize: 13, color: AppTheme.zinc400);
    if (widget.onTap == null) {
      return Text(
        widget.text,
        textAlign: TextAlign.left,
        maxLines: widget.maxLines,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Text(
          widget.text,
          textAlign: TextAlign.left,
          maxLines: widget.maxLines,
          overflow: TextOverflow.ellipsis,
          style: baseStyle.copyWith(
            decoration:
                _hovered ? TextDecoration.underline : TextDecoration.none,
            color: _hovered ? AppTheme.zinc100 : baseStyle.color,
          ),
        ),
      ),
    );
  }
}

class TrackMenu {
  TrackMenu._();

  static Future<void> show({
    required BuildContext context,
    required Offset globalPosition,
    required UiTrackRow track,
    required PlayerController controller,
    VoidCallback? onPlay,
    ValueChanged<String>? onOpenArtist,
    ValueChanged<PlatformInt64>? onOpenAlbum,
    VoidCallback? onRemoveFromPlaylist,
  }) async {
    final isFav = controller.isFavorite(track.id);
    final hasConnectedPc = controller.hasConnectedComputer;
    final useBottomSheet =
        Platform.isAndroid || MediaQuery.sizeOf(context).width < 700;

    final String? action;
    if (useBottomSheet) {
      action = await _showMobileSheet(
        context: context,
        track: track,
        isFav: isFav,
        hasRemoveFromPlaylist: onRemoveFromPlaylist != null,
        hasArtist: track.artist.isNotEmpty && onOpenArtist != null,
        hasAlbum: track.albumId != null && onOpenAlbum != null,
        hasConnectedPc: hasConnectedPc,
      );
    } else {
      final overlay =
          Overlay.of(context, rootOverlay: true).context.findRenderObject()
              as RenderBox?;
      if (overlay == null) return;
      final position = RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 1, 1),
        Offset.zero & overlay.size,
      );
      action = await showMenu<String>(
        context: context,
        useRootNavigator: true,
        position: position,
        color: AppTheme.zinc900,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusSm),
          side: const BorderSide(color: AppTheme.zinc800),
        ),
        items: [
          PopupMenuItem<String>(
            value: 'play',
            child: _MenuRow(icon: AppIcons.play, label: t('Play')),
          ),
          PopupMenuItem<String>(
            value: 'play_next',
            child: _MenuRow(
                icon: AppIcons.playlistPlay, label: t('Play Next')),
          ),
          PopupMenuItem<String>(
            value: 'enqueue',
            child: _MenuRow(icon: AppIcons.queue, label: t('Add to Queue')),
          ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'favorite',
            child: _MenuRow(
              icon: AppIcons.star,
              label: isFav
                  ? t('Remove from Favorites')
                  : t('Add to Favorites'),
              accent: isFav,
            ),
          ),
          PopupMenuItem<String>(
            value: 'playlist',
            child: _MenuRow(icon: AppIcons.plus, label: t('Add to Playlist...')),
          ),
          if (onRemoveFromPlaylist != null)
            PopupMenuItem<String>(
              value: 'remove_playlist',
              child: _MenuRow(
                icon: AppIcons.close,
                label: t('Remove from Playlist'),
              ),
            ),
          PopupMenuItem<String>(
            value: 'edit_tags',
            child: _MenuRow(
              icon: AppIcons.tag,
              label: t('Edit Tags...'),
            ),
          ),
          PopupMenuItem<String>(
            value: 'match_metadata',
            child: _MenuRow(
              icon: AppIcons.search,
              label: t('Match track metadata'),
            ),
          ),
          if (track.artist.isNotEmpty && onOpenArtist != null) ...[
            const PopupMenuDivider(),
            PopupMenuItem<String>(
              value: 'artist',
              child: _MenuRow(icon: AppIcons.artists, label: t('Go to Artist')),
            ),
          ],
          if (track.albumId != null && onOpenAlbum != null)
            PopupMenuItem<String>(
              value: 'album',
              child: _MenuRow(icon: AppIcons.albums, label: t('Go to Album')),
            ),
          if (hasConnectedPc)
            PopupMenuItem<String>(
              value: 'send_to_pc',
              child: _MenuRow(
                icon: AppIcons.upload,
                label: t('Send to PC (Wi-Fi)'),
              ),
            ),
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: 'hide',
            child: _MenuRow(
              icon: AppIcons.eyeOff,
              label: t('Hide from Library'),
            ),
          ),
          PopupMenuItem<String>(
            value: 'trash',
            child: _MenuRow(
              icon: AppIcons.delete,
              label: t('Move to Trash'),
              danger: true,
            ),
          ),
        ],
      );
    }

    if (action == null) return;
    switch (action) {
      case 'play':
        if (onPlay != null) {
          onPlay();
        } else {
          await controller.playTracks([track.path], 0);
        }
      case 'play_next':
        await controller.insertNextTracks([track.path]);
      case 'enqueue':
        await controller.enqueueTracks([track.path]);
      case 'favorite':
        await controller.toggleFavorite(track.id);
      case 'playlist':
        if (context.mounted) {
          await showAddToPlaylistDialog(
            context: context,
            controller: controller,
            trackIds: [track.id],
          );
        }
      case 'remove_playlist':
        onRemoveFromPlaylist?.call();
      case 'edit_tags':
        if (context.mounted) {
          await showTagEditorDialog(
            context: context,
            controller: controller,
            track: track,
          );
        }
      case 'match_metadata':
        if (context.mounted) {
          await showTrackMetadataMatchDialog(context, controller, track);
        }
      case 'artist':
        if (track.artist.isNotEmpty) {
          onOpenArtist?.call(track.artist);
        }
      case 'album':
        if (track.albumId != null) {
          onOpenAlbum?.call(track.albumId!);
        }
      case 'send_to_pc':
        final saved = await controller.transferPushTrack(track.id);
        if (context.mounted) {
          final messenger = ScaffoldMessenger.of(context);
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
              content: Text(
                saved != null
                    ? t('Sent "{title}" to PC', {'title': track.title})
                    : (controller.lastError ?? t('Track transfer failed.')),
              ),
            ),
          );
        }
      case 'hide':
        final ok = await controller.hideTrack(track.id, hidden: true);
        if (ok && context.mounted) {
          final messenger = ScaffoldMessenger.of(context);
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
              persist: false,
              content: Text(t('Hidden "{title}"', {'title': track.title})),
              action: SnackBarAction(
                label: t('Undo'),
                onPressed: () {
                  controller.hideTrack(track.id, hidden: false);
                },
              ),
            ),
          );
        }
      case 'trash':
        if (!context.mounted) return;
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            backgroundColor: AppTheme.zinc900,
            title: Text(
              t('Move to Trash?'),
              style: const TextStyle(color: AppTheme.zinc100),
            ),
            content: Text(
              t(
                '"{title}" will be moved to NeoModern Trash. You can restore it later from Settings → Trash.',
                {'title': track.title},
              ),
              style: const TextStyle(color: AppTheme.zinc300, fontSize: 13.5),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(t('Cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.danger,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(t('Move to Trash')),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        final trashed = await controller.trashTrack(track.id);
        if (trashed != null && context.mounted) {
          final messenger = ScaffoldMessenger.of(context);
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
              persist: false,
              content:
                  Text(t('Moved "{title}" to Trash', {'title': track.title})),
              action: SnackBarAction(
                label: t('Undo'),
                onPressed: () {
                  controller.restoreTrashedTrack(trashed.id);
                },
              ),
            ),
          );
        }
    }
  }

  static Future<String?> _showMobileSheet({
    required BuildContext context,
    required UiTrackRow track,
    required bool isFav,
    required bool hasRemoveFromPlaylist,
    required bool hasArtist,
    required bool hasAlbum,
    required bool hasConnectedPc,
  }) {
    final subtitle = [
      if (track.artist.isNotEmpty) track.artist,
      if (track.album.isNotEmpty) track.album,
    ].join(' · ');

    Widget item({
      required BuildContext sheetCtx,
      required String value,
      required IconData icon,
      required String label,
      bool accent = false,
      bool danger = false,
    }) {
      final fg = danger
          ? AppTheme.danger
          : (accent ? AppTheme.accent400 : AppTheme.zinc100);
      final iconColor = danger
          ? AppTheme.danger
          : (accent ? AppTheme.accent400 : AppTheme.zinc300);
      return ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -0.5),
        leading: Icon(
          icon,
          size: 19,
          color: iconColor,
        ),
        title: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: fg,
          ),
        ),
        onTap: () => Navigator.of(sheetCtx).pop(value),
      );
    }

    return showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: AppTheme.zinc900,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.radiusSm)),
        side: BorderSide(color: AppTheme.hairline),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.78,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 10, bottom: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc700,
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(
                    children: [
                      CoverArt(
                        path: track.cover,
                        size: 44,
                        borderRadius: 2,
                        iconSize: 20,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.editorialPaper,
                              ),
                            ),
                            if (subtitle.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: AppTheme.hairline),
                const SizedBox(height: 4),
                item(
                  sheetCtx: sheetCtx,
                  value: 'play',
                  icon: AppIcons.play,
                  label: t('Play'),
                ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'play_next',
                  icon: AppIcons.playlistPlay,
                  label: t('Play Next'),
                ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'enqueue',
                  icon: AppIcons.queue,
                  label: t('Add to Queue'),
                ),
                const Divider(height: 12, color: AppTheme.hairline),
                item(
                  sheetCtx: sheetCtx,
                  value: 'favorite',
                  icon: AppIcons.star,
                  label: isFav
                      ? t('Remove from Favorites')
                      : t('Add to Favorites'),
                  accent: isFav,
                ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'playlist',
                  icon: AppIcons.plus,
                  label: t('Add to Playlist...'),
                ),
                if (hasRemoveFromPlaylist)
                  item(
                    sheetCtx: sheetCtx,
                    value: 'remove_playlist',
                    icon: AppIcons.close,
                    label: t('Remove from Playlist'),
                  ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'edit_tags',
                  icon: AppIcons.tag,
                  label: t('Edit Tags...'),
                ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'match_metadata',
                  icon: AppIcons.search,
                  label: t('Match track metadata'),
                ),
                if (hasArtist || hasAlbum)
                  const Divider(height: 12, color: AppTheme.hairline),
                if (hasArtist)
                  item(
                    sheetCtx: sheetCtx,
                    value: 'artist',
                    icon: AppIcons.artists,
                    label: t('Go to Artist'),
                  ),
                if (hasAlbum)
                  item(
                    sheetCtx: sheetCtx,
                    value: 'album',
                    icon: AppIcons.albums,
                    label: t('Go to Album'),
                  ),
                const Divider(height: 12, color: AppTheme.hairline),
                if (hasConnectedPc)
                  item(
                    sheetCtx: sheetCtx,
                    value: 'send_to_pc',
                    icon: AppIcons.upload,
                    label: t('Send to PC (Wi-Fi)'),
                  ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'hide',
                  icon: AppIcons.eyeOff,
                  label: t('Hide from Library'),
                ),
                item(
                  sheetCtx: sheetCtx,
                  value: 'trash',
                  icon: AppIcons.delete,
                  label: t('Move to Trash'),
                  danger: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class TrackMoreButton extends StatelessWidget {
  const TrackMoreButton({
    super.key,
    required this.track,
    required this.controller,
    this.onPlay,
    this.onOpenArtist,
    this.onOpenAlbum,
    this.onRemoveFromPlaylist,
  });

  final UiTrackRow track;
  final PlayerController controller;
  final VoidCallback? onPlay;
  final ValueChanged<String>? onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenAlbum;
  final VoidCallback? onRemoveFromPlaylist;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: t('More options'),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      style: IconButton.styleFrom(
        minimumSize: const Size(32, 32),
        maximumSize: const Size(32, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: const Icon(
        AppIcons.more,
        size: 18,
        color: AppTheme.zinc500,
      ),
      onPressed: () {
        final box = context.findRenderObject() as RenderBox?;
        if (box == null) return;
        final pos = box.localToGlobal(box.size.bottomRight(Offset.zero));
        TrackMenu.show(
          context: context,
          globalPosition: pos,
          track: track,
          controller: controller,
          onPlay: onPlay,
          onOpenArtist: onOpenArtist,
          onOpenAlbum: onOpenAlbum,
          onRemoveFromPlaylist: onRemoveFromPlaylist,
        );
      },
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.label,
    this.accent = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final bool accent;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final iconColor = danger
        ? AppTheme.danger
        : (accent ? AppTheme.accent500 : AppTheme.zinc400);
    final textColor = danger
        ? AppTheme.danger
        : (accent ? AppTheme.accent500 : AppTheme.zinc100);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: 17,
          color: iconColor,
        ),
        const SizedBox(width: 10),
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: textColor,
          ),
        ),
      ],
    );
  }
}

Future<String?> showTextPromptDialog({
  required BuildContext context,
  required String title,
  required String hintText,
  required String confirmLabel,
  String initialValue = '',
}) async {
  final textCtrl = TextEditingController(text: initialValue);
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.zinc800),
      ),
      title: Text(title, style: const TextStyle(fontSize: 16)),
      content: SizedBox(
        width: 340,
        child: TextField(
          controller: textCtrl,
          autofocus: true,
          decoration: InputDecoration(hintText: hintText),
          onSubmitted: (v) {
            final trimmed = v.trim();
            if (trimmed.isNotEmpty) {
              Navigator.of(ctx).pop(trimmed);
            }
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(t('Cancel')),
        ),
        FilledButton(
          onPressed: () {
            final trimmed = textCtrl.text.trim();
            if (trimmed.isNotEmpty) {
              Navigator.of(ctx).pop(trimmed);
            }
          },
          style: FilledButton.styleFrom(
            backgroundColor: AppTheme.accent500,
            foregroundColor: AppTheme.zinc950,
          ),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  textCtrl.dispose();
  return result;
}

Future<void> showAddToPlaylistDialog({
  required BuildContext context,
  required PlayerController controller,
  required List<PlatformInt64> trackIds,
}) async {
  if (trackIds.isEmpty) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.zinc800),
      ),
      title: Text(t('Add to Playlist'), style: const TextStyle(fontSize: 16)),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OutlinedButton.icon(
              onPressed: () async {
                final name = await showTextPromptDialog(
                  context: ctx,
                  title: t('New Playlist'),
                  hintText: t('Playlist name'),
                  confirmLabel: t('Create'),
                );
                if (name != null) {
                  final created = await controller.createPlaylist(name);
                  if (created != null) {
                    await controller.addTracksToPlaylist(created.id, trackIds);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  }
                }
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.accent500,
                side: const BorderSide(color: AppTheme.zinc800),
              ),
              icon: const Icon(AppIcons.plus, size: 18),
              label: Text(t('Create New Playlist')),
            ),
            const SizedBox(height: 10),
            if (controller.playlists.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  t('No playlists yet.'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppTheme.zinc400,
                    fontSize: 13,
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: controller.playlists.length,
                  itemBuilder: (_, idx) {
                    final pl = controller.playlists[idx];
                    return ListTile(
                      dense: true,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                      ),
                      leading: const Icon(
                        AppIcons.queue,
                        size: 18,
                        color: AppTheme.zinc400,
                      ),
                      title: Text(
                        pl.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        t('{n} tracks', {'n': pl.trackCount}),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.zinc500,
                        ),
                      ),
                      onTap: () async {
                        await controller.addTracksToPlaylist(pl.id, trackIds);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(t('Close')),
        ),
      ],
    ),
  );
}

/// Spotify-style two-step `+` save button handler for a library track.
///
/// First tap adds the track to Favorites. When already favorited, a second tap
/// opens the Save-to-Playlists dialog/sheet where the user can add/remove the
/// track from playlists or uncheck Favorites.
Future<void> handleTrackSaveTap({
  required BuildContext context,
  required PlayerController controller,
  required PlatformInt64 trackId,
}) async {
  if (!controller.isFavorite(trackId)) {
    await controller.toggleFavorite(trackId);
    return;
  }
  if (!context.mounted) return;
  await showSaveToPlaylistsDialog(
    context: context,
    controller: controller,
    trackId: trackId,
  );
}

/// Spotify-style two-step `+` save button handler for the currently playing
/// local track (used in `PlayerBar`, `MiniPlayer`, and `NowPlayingSheet`).
Future<void> handleCurrentTrackSaveTap({
  required BuildContext context,
  required PlayerController controller,
}) async {
  if (!controller.isCurrentFavorite) {
    await controller.toggleCurrentFavorite();
    return;
  }
  final currentPath = controller.snapshot.current?.path;
  if (currentPath == null) return;

  PlatformInt64? trackId = controller.currentTrackRow?.id;
  if (trackId == null) {
    for (final fav in controller.favoriteTracks) {
      if (fav.path == currentPath) {
        trackId = fav.id;
        break;
      }
    }
  }
  if (trackId == null) {
    await controller.toggleCurrentFavorite();
    return;
  }
  if (!context.mounted) return;
  await showSaveToPlaylistsDialog(
    context: context,
    controller: controller,
    trackId: trackId,
  );
}

/// Shows a Spotify-style playlist membership picker for [trackId] allowing the
/// user to toggle Favorites and add/remove the track across playlists.
///
/// Renders as a modal bottom sheet on narrow viewports (`< 680px`) and as a
/// dialog on desktop.
Future<void> showSaveToPlaylistsDialog({
  required BuildContext context,
  required PlayerController controller,
  required PlatformInt64 trackId,
}) async {
  final isMobile = MediaQuery.sizeOf(context).width < 680;
  if (isMobile) {
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: AppTheme.zinc900,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusSm),
        ),
        side: BorderSide(color: AppTheme.hairline),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(sheetCtx).bottom,
          ),
          child: _SaveToPlaylistsSheet(
            controller: controller,
            trackId: trackId,
            isSheet: true,
          ),
        ),
      ),
    );
    return;
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: AppTheme.zinc900,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        side: const BorderSide(color: AppTheme.hairline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380, maxHeight: 520),
        child: _SaveToPlaylistsSheet(
          controller: controller,
          trackId: trackId,
          isSheet: false,
        ),
      ),
    ),
  );
}

class _SaveToPlaylistsSheet extends StatefulWidget {
  const _SaveToPlaylistsSheet({
    required this.controller,
    required this.trackId,
    required this.isSheet,
  });

  final PlayerController controller;
  final PlatformInt64 trackId;
  final bool isSheet;

  @override
  State<_SaveToPlaylistsSheet> createState() => _SaveToPlaylistsSheetState();
}

class _SaveToPlaylistsSheetState extends State<_SaveToPlaylistsSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  late bool _initialFavorite;
  late bool _favoriteChecked;
  final Set<PlatformInt64> _initialPlaylistIds = {};
  final Set<PlatformInt64> _checkedPlaylistIds = {};
  bool _loadingMembership = true;
  bool _saving = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _initialFavorite = widget.controller.isFavorite(widget.trackId);
    _favoriteChecked = _initialFavorite;
    _loadMembership();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadMembership() async {
    final playlists = widget.controller.playlists;
    if (playlists.isEmpty) {
      if (mounted) setState(() => _loadingMembership = false);
      return;
    }
    try {
      final results = await Future.wait(
        playlists.map((pl) async {
          try {
            final tracks = await widget.controller.fetchPlaylistTracks(pl.id);
            final contains = tracks.any((tr) => tr.id == widget.trackId);
            return (pl.id, contains);
          } catch (_) {
            return (pl.id, false);
          }
        }),
      );
      if (!mounted) return;
      setState(() {
        for (final entry in results) {
          if (entry.$2) {
            _initialPlaylistIds.add(entry.$1);
            _checkedPlaylistIds.add(entry.$1);
          }
        }
        _loadingMembership = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMembership = false);
    }
  }

  Future<void> _createPlaylist() async {
    final name = await showTextPromptDialog(
      context: context,
      title: t('New Playlist'),
      hintText: t('Playlist name'),
      confirmLabel: t('Create'),
    );
    if (name == null || !mounted) return;
    final created = await widget.controller.createPlaylist(name);
    if (created != null && mounted) {
      setState(() {
        _checkedPlaylistIds.add(created.id);
      });
    }
  }

  Future<void> _applyAndClose() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final ctrl = widget.controller;
      if (_favoriteChecked != _initialFavorite) {
        await ctrl.toggleFavorite(widget.trackId);
      }
      for (final id in _checkedPlaylistIds) {
        if (!_initialPlaylistIds.contains(id)) {
          await ctrl.addTracksToPlaylist(id, [widget.trackId]);
        }
      }
      for (final id in _initialPlaylistIds) {
        if (!_checkedPlaylistIds.contains(id)) {
          await ctrl.removeTrackFromPlaylist(id, widget.trackId);
        }
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final playlists = widget.controller.playlists;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? playlists
        : playlists.where((p) => p.name.toLowerCase().contains(q)).toList();

    return Padding(
      padding: EdgeInsets.fromLTRB(16, widget.isSheet ? 10 : 16, 16, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isSheet)
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: AppTheme.zinc700,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: Text(
                  t('Add to Playlist'),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.zinc100,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _saving ? null : _createPlaylist,
                style: TextButton.styleFrom(
                  foregroundColor: AppTheme.editorialPaper,
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(AppIcons.plus, size: 16),
                label: Text(t('New Playlist')),
              ),
            ],
          ),
          if (playlists.length >= 4) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: t('Find a playlist'),
                prefixIcon: const Icon(
                  AppIcons.search,
                  size: 16,
                  color: AppTheme.zinc400,
                ),
                isDense: true,
              ),
            ),
          ],
          const SizedBox(height: 10),
          // Favorites toggle row
          _PlaylistCheckTile(
            title: t('Favorites'),
            subtitle: t('{n} tracks', {'n': widget.controller.favoriteCount}),
            checked: _favoriteChecked,
            leading: Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                gradient: AppTheme.favoritesGradient,
                borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                border: Border.all(color: AppTheme.hairline),
              ),
              alignment: Alignment.center,
              child: const Icon(
                AppIcons.star,
                size: 16,
                color: AppTheme.signalRec,
              ),
            ),
            onTap: _saving
                ? null
                : () => setState(() => _favoriteChecked = !_favoriteChecked),
          ),
          if (playlists.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Divider(height: 1, color: AppTheme.hairline),
            ),
            if (_loadingMembership)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 18),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (filtered.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  t('No matching playlists.'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppTheme.zinc400, fontSize: 13),
                ),
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: widget.isSheet ? 280 : 250,
                ),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: filtered.length,
                  itemBuilder: (_, idx) {
                    final pl = filtered[idx];
                    final checked = _checkedPlaylistIds.contains(pl.id);
                    return _PlaylistCheckTile(
                      title: pl.name,
                      subtitle: t('{n} tracks', {'n': pl.trackCount}),
                      checked: checked,
                      leading: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: AppTheme.zinc800,
                          borderRadius:
                              BorderRadius.circular(AppTheme.radiusXs),
                          border: Border.all(color: AppTheme.hairline),
                        ),
                        alignment: Alignment.center,
                        child: const Icon(
                          AppIcons.queue,
                          size: 16,
                          color: AppTheme.zinc400,
                        ),
                      ),
                      onTap: _saving
                          ? null
                          : () => setState(() {
                                if (checked) {
                                  _checkedPlaylistIds.remove(pl.id);
                                } else {
                                  _checkedPlaylistIds.add(pl.id);
                                }
                              }),
                    );
                  },
                ),
              ),
          ],
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _saving ? null : () => Navigator.of(context).pop(),
                child: Text(t('Cancel')),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _saving ? null : _applyAndClose,
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.editorialPaper,
                  foregroundColor: AppTheme.editorialInk,
                ),
                child: Text(t('Done')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlaylistCheckTile extends StatelessWidget {
  const _PlaylistCheckTile({
    required this.title,
    required this.subtitle,
    required this.checked,
    required this.leading,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool checked;
  final Widget leading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Row(
          children: [
            leading,
            const SizedBox(width: 10),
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
                      fontWeight: FontWeight.w500,
                      color: AppTheme.zinc100,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppTheme.zinc500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              checked ? AppIcons.saveChecked : AppIcons.saveAdd,
              size: 18,
              color: checked ? AppTheme.editorialPaper : AppTheme.zinc500,
            ),
          ],
        ),
      ),
    );
  }
}
