import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/cover_art.dart';
import 'package:neomodern/ui/track_menu.dart';
import 'package:neomodern/ui/widgets/format_badge.dart';
import 'package:neomodern/ui/widgets/motion_primitives.dart';

/// Shared hover-aware desktop track row matching Spotify/Svelte track lists.
///
/// Renders [EqualizerIndicator] in `accent400` in the `#` column while playing,
/// highlights active titles in `accent400`, reveals [AnimatedSaveButton] on row
/// hover (always visible if saved), and reveals [TrackMoreButton] on hover.
class DesktopTrackRow extends StatefulWidget {
  // Fixed slot widths shared with the list headers so header labels and row
  // cells line up on the same left edge in every list view.
  static const double leftCoverSlotWidth = 50; // 38 cover + 12 gap
  static const double columnGapWidth = 12;
  static const double playCountSlotWidth = 84; // 12 gap + 72
  static const double badgeSlotWidth = 48;
  static const double saveSlotWidth = 30;
  static const double durationSlotWidth = 52;
  static const double trailingActionSlotWidth = 40; // 8 gap + 32
  static const double trailingBeforeDuration =
      14 + badgeSlotWidth + 14 + saveSlotWidth + 12; // 118
  static const double trailingAfterDuration = 10 + 32; // 42

  const DesktopTrackRow({
    super.key,
    required this.indexLabel,
    required this.track,
    required this.controller,
    required this.onTap,
    required this.onPlay,
    this.isActive = false,
    this.isSelected = false,
    this.showCover = true,
    this.showArtist = true,
    this.showArtistUnderTitle = false,
    this.showAlbum = true,
    this.showDivider = true,
    this.playCount,
    this.horizontalPadding = 24,
    this.numberColumnWidth = 40,
    this.leadingDragHandle,
    this.trailingAction,
    this.onOpenArtist,
    this.onOpenAlbum,
    this.onRemoveFromPlaylist,
  });

  final String indexLabel;
  final UiTrackRow track;
  final PlayerController controller;
  final VoidCallback onTap;
  final VoidCallback onPlay;
  final bool isActive;
  final bool isSelected;
  final bool showCover;
  final bool showArtist;
  final bool showArtistUnderTitle;
  final bool showAlbum;
  final bool showDivider;
  final BigInt? playCount;
  final double horizontalPadding;
  final double numberColumnWidth;
  final Widget? leadingDragHandle;
  final Widget? trailingAction;
  final ValueChanged<String>? onOpenArtist;
  final ValueChanged<PlatformInt64>? onOpenAlbum;
  final VoidCallback? onRemoveFromPlaylist;

  @override
  State<DesktopTrackRow> createState() => _DesktopTrackRowState();
}

class _DesktopTrackRowState extends State<DesktopTrackRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final isFav = ctrl.isFavorite(widget.track.id);
    final isPlayingHere = widget.isActive && ctrl.isPlaying;

    final Color rowBg;
    if (widget.isSelected) {
      rowBg = AppTheme.accent500.withValues(alpha: 0.12);
    } else if (widget.isActive) {
      rowBg = AppTheme.zinc800;
    } else if (_hovered) {
      rowBg = AppTheme.zinc900;
    } else {
      rowBg = Colors.transparent;
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapDown: (d) => TrackMenu.show(
          context: context,
          globalPosition: d.globalPosition,
          track: widget.track,
          controller: ctrl,
          onPlay: widget.onPlay,
          onOpenArtist: widget.onOpenArtist,
          onOpenAlbum: widget.onOpenAlbum,
          onRemoveFromPlaylist: widget.onRemoveFromPlaylist,
        ),
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: widget.horizontalPadding),
          decoration: BoxDecoration(
            color: rowBg,
            border: widget.showDivider
                ? const Border(
                    bottom: BorderSide(color: AppTheme.hairline),
                  )
                : null,
          ),
          child: Row(
            children: [
              if (widget.leadingDragHandle != null) widget.leadingDragHandle!,
              SizedBox(
                width: widget.numberColumnWidth,
                child: isPlayingHere
                    ? const Align(
                        alignment: Alignment.centerLeft,
                        child: EqualizerIndicator(
                          playing: true,
                          color: AppTheme.signalRec,
                          height: 14,
                        ),
                      )
                    : Text(
                        widget.indexLabel,
                        style: AppTheme.monoStyle(
                          fontSize: 11.5,
                          fontWeight: widget.isActive
                              ? FontWeight.w700
                              : FontWeight.w400,
                          color: widget.isActive
                              ? AppTheme.signalRec
                              : AppTheme.zinc500,
                        ),
                      ),
              ),
              Expanded(
                flex: 4,
                child: Row(
                  children: [
                    if (widget.showCover) ...[
                      CoverArt(
                        path: widget.track.cover,
                        size: 38,
                        borderRadius: 2,
                        iconSize: 16,
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          HoverLinkText(
                            text: widget.track.title,
                            onTap: widget.track.albumId != null &&
                                    widget.onOpenAlbum != null
                                ? () => widget.onOpenAlbum!(
                                      widget.track.albumId!,
                                    )
                                : null,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: widget.isActive
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: widget.isActive
                                  ? AppTheme.editorialPaper
                                  : AppTheme.zinc100,
                            ),
                          ),
                          if (widget.showArtistUnderTitle &&
                              widget.track.artist.isNotEmpty)
                            HoverLinkText(
                              text: widget.track.artist,
                              onTap: widget.onOpenArtist != null
                                  ? () => widget.onOpenArtist!(
                                        widget.track.artist,
                                      )
                                  : null,
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.zinc400,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.showArtist) ...[
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: HoverLinkText(
                    text: widget.track.artist.isNotEmpty
                        ? widget.track.artist
                        : t('Unknown Artist'),
                    onTap: widget.track.artist.isNotEmpty &&
                            widget.onOpenArtist != null
                        ? () => widget.onOpenArtist!(widget.track.artist)
                        : null,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ),
              ],
              if (widget.showAlbum) ...[
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: HoverLinkText(
                    text: widget.track.album.isNotEmpty
                        ? widget.track.album
                        : t('Unknown Album'),
                    onTap: widget.track.albumId != null &&
                            widget.onOpenAlbum != null
                        ? () => widget.onOpenAlbum!(widget.track.albumId!)
                        : null,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppTheme.zinc400,
                    ),
                  ),
                ),
              ],
              if (widget.playCount != null) ...[
                const SizedBox(width: 12),
                SizedBox(
                  width: 72,
                  child: widget.playCount! > BigInt.zero
                      ? Text(
                          t('{n} plays', {'n': widget.playCount}),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.monoStyle(
                            fontSize: 11.5,
                            color: AppTheme.zinc500,
                          ),
                        )
                      : null,
                ),
              ],
              const SizedBox(width: 14),
              SizedBox(
                width: DesktopTrackRow.badgeSlotWidth,
                child: ctrl.showFormatBadges
                    ? Align(
                        alignment: Alignment.centerRight,
                        child: AudioFormatBadge(path: widget.track.path),
                      )
                    : null,
              ),
              const SizedBox(width: 14),
              SizedBox(
                width: DesktopTrackRow.saveSlotWidth,
                child: Center(
                  child: AnimatedSaveButton(
                    isSaved: isFav,
                    size: 16,
                    revealOnHover: true,
                    isRowHovered: _hovered,
                    onPressed: () => handleTrackSaveTap(
                      context: context,
                      controller: ctrl,
                      trackId: widget.track.id,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: DesktopTrackRow.durationSlotWidth,
                child: Text(
                  formatDurationMs(widget.track.durationMs),
                  textAlign: TextAlign.right,
                  style: AppTheme.monoStyle(
                    fontSize: 11.5,
                    color: AppTheme.zinc400,
                  ),
                ),
              ),
              if (widget.trailingAction != null) ...[
                const SizedBox(width: 8),
                SizedBox(
                  width: 32,
                  height: 32,
                  child: Center(
                    child: AnimatedOpacity(
                      opacity: _hovered ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 140),
                      child: widget.trailingAction!,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 10),
              SizedBox(
                width: 32,
                height: 32,
                child: Center(
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 140),
                    child: TrackMoreButton(
                      track: widget.track,
                      controller: ctrl,
                      onPlay: widget.onPlay,
                      onOpenArtist: widget.onOpenArtist,
                      onOpenAlbum: widget.onOpenAlbum,
                      onRemoveFromPlaylist: widget.onRemoveFromPlaylist,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
