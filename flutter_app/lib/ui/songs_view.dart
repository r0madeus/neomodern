import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/selection_bar.dart';
import 'package:neomodern/ui/track_menu.dart';
import 'package:neomodern/ui/widgets/smooth_scroll.dart';
import 'package:neomodern/ui/widgets/track_row.dart';

class SongsView extends StatefulWidget {
  const SongsView({
    super.key,
    required this.controller,
    required this.onOpenArtist,
    required this.onOpenAlbum,
    required this.onOpenSettings,
  });

  final PlayerController controller;
  final ValueChanged<String> onOpenArtist;
  final ValueChanged<PlatformInt64> onOpenAlbum;
  final VoidCallback onOpenSettings;

  @override
  State<SongsView> createState() => _SongsViewState();
}

class _SongsViewState extends State<SongsView> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  final Set<int> _selectedIndices = {};
  int? _selectionAnchor;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      _selectedIndices.clear();
      _selectionAnchor = null;
      widget.controller.setTrackSearch(value);
    });
  }

  void _handleRowTap(int index) {
    final keys = HardwareKeyboard.instance;
    final ctrlHeld = keys.isControlPressed || keys.isMetaPressed;
    final shiftHeld = keys.isShiftPressed;

    if (shiftHeld) {
      final anchor = _selectionAnchor ?? index;
      final start = anchor < index ? anchor : index;
      final end = anchor > index ? anchor : index;
      setState(() {
        if (!ctrlHeld) _selectedIndices.clear();
        for (var i = start; i <= end; i++) {
          _selectedIndices.add(i);
        }
      });
      return;
    }

    if (ctrlHeld) {
      setState(() {
        if (_selectedIndices.contains(index)) {
          _selectedIndices.remove(index);
        } else {
          _selectedIndices.add(index);
        }
        _selectionAnchor = index;
      });
      return;
    }

    if (_selectedIndices.isNotEmpty) {
      setState(() {
        _selectedIndices.clear();
        _selectionAnchor = null;
      });
    }
    unawaited(widget.controller.playAllFromSearch(index));
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final activePath = ctrl.snapshot.current?.path;

    final selectedTracks = <UiTrackRow>[];
    for (final idx in _selectedIndices) {
      if (idx >= 0 && idx < ctrl.trackCount) {
        final tr = ctrl.trackAt(idx);
        if (tr != null) selectedTracks.add(tr);
      }
    }
    final allStarred = selectedTracks.isNotEmpty &&
        selectedTracks.every((tr) => ctrl.isFavorite(tr.id));

    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 14),
              child: Row(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t('Songs'),
                        style: AppTheme.displayStyle(
                          fontSize: 26,
                          color: AppTheme.editorialPaper,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        t('{n} tracks', {'n': ctrl.trackCount}),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                  const SizedBox(width: 18),
                  FilledButton.icon(
                    onPressed: ctrl.trackCount > 0
                        ? () => ctrl.playAllFromSearch(0)
                        : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent500,
                      foregroundColor: AppTheme.zinc950,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(AppIcons.play, size: 18),
                    label: Text(
                      t('Play All'),
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: ctrl.trackCount > 0
                        ? () => unawaited(ctrl.setTrackSort('added'))
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: ctrl.trackSortBy == 'added'
                          ? AppTheme.accent400
                          : AppTheme.zinc300,
                      side: BorderSide(
                        color: ctrl.trackSortBy == 'added'
                            ? AppTheme.accent500.withValues(alpha: 0.55)
                            : AppTheme.zinc800,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(AppIcons.sort, size: 15),
                    label: Text(
                      t('Recently added'),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  const Spacer(),
                  SizedBox(
                    width: 280,
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: _onSearchChanged,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText: t('Search songs, artists, albums...'),
                        prefixIcon: const Icon(
                          AppIcons.search,
                          size: 18,
                          color: AppTheme.zinc500,
                        ),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon:
                                    const Icon(AppIcons.close, size: 16),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  _selectedIndices.clear();
                                  _selectionAnchor = null;
                                  ctrl.setTrackSearch('');
                                  setState(() {});
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: AppTheme.zinc800)),
              ),
              child: Row(
                children: [
                  const SizedBox(
                    width: 40,
                    child: Text('#',
                        style:
                            TextStyle(fontSize: 11.5, color: AppTheme.zinc500)),
                  ),
                  Expanded(
                    flex: 4,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: DesktopTrackRow.leftCoverSlotWidth,
                      ),
                      child: _SortableColumnHeader(
                        label: t('Title'),
                        active: ctrl.trackSortBy == 'title',
                        ascending: ctrl.trackSortDir == 'asc',
                        onTap: () => unawaited(ctrl.setTrackSort('title')),
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: DesktopTrackRow.columnGapWidth,
                      ),
                      child: _SortableColumnHeader(
                        label: t('Artist'),
                        active: ctrl.trackSortBy == 'artist',
                        ascending: ctrl.trackSortDir == 'asc',
                        onTap: () => unawaited(ctrl.setTrackSort('artist')),
                      ),
                    ),
                  ),
                  Expanded(
                    flex: 3,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: DesktopTrackRow.columnGapWidth,
                      ),
                      child: _SortableColumnHeader(
                        label: t('Album'),
                        active: ctrl.trackSortBy == 'album',
                        ascending: ctrl.trackSortDir == 'asc',
                        onTap: () => unawaited(ctrl.setTrackSort('album')),
                      ),
                    ),
                  ),
                  const SizedBox(
                    width: DesktopTrackRow.trailingBeforeDuration,
                  ),
                  SizedBox(
                    width: DesktopTrackRow.durationSlotWidth,
                    child: _SortableColumnHeader(
                      label: t('Time'),
                      alignRight: true,
                      active: ctrl.trackSortBy == 'duration',
                      ascending: ctrl.trackSortDir == 'asc',
                      onTap: () => unawaited(ctrl.setTrackSort('duration')),
                    ),
                  ),
                  const SizedBox(
                    width: DesktopTrackRow.trailingAfterDuration,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ctrl.trackCount == 0
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            ctrl.trackSearch.isNotEmpty
                                ? t('No matching songs found.')
                                : t('No songs in library yet.'),
                            style: const TextStyle(color: AppTheme.zinc400),
                          ),
                          if (ctrl.trackSearch.isEmpty) ...[
                            const SizedBox(height: 12),
                            OutlinedButton.icon(
                              onPressed: widget.onOpenSettings,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppTheme.accent400,
                                side: const BorderSide(color: AppTheme.zinc800),
                              ),
                              icon: const Icon(AppIcons.folderOpen,
                                  size: 17),
                              label: Text(t('Add Music Folder in Settings')),
                            ),
                          ],
                        ],
                      ),
                    )
                  : SmoothScrollWrapper(
                      builder: (context, scrollController) => ListView.builder(
                        controller: scrollController,
                        padding: EdgeInsets.only(
                          bottom: selectedTracks.isNotEmpty ? 76 : 12,
                        ),
                        itemCount: ctrl.trackCount,
                        itemExtent: 56,
                        itemBuilder: (context, index) {
                          final track = ctrl.trackAt(index);
                          if (track == null) {
                            return const _TrackRowSkeleton();
                          }
                          final isActive = activePath == track.path;
                          final isSelected = _selectedIndices.contains(index);
                          void playHere() => ctrl.playAllFromSearch(index);

                          return DesktopTrackRow(
                            indexLabel: '${index + 1}',
                            track: track,
                            controller: ctrl,
                            isActive: isActive,
                            isSelected: isSelected,
                            onTap: () => _handleRowTap(index),
                            onPlay: playHere,
                            onOpenArtist: widget.onOpenArtist,
                            onOpenAlbum: widget.onOpenAlbum,
                          );
                        },
                      ),
                    ),
            ),
          ],
        ),
        TrackSelectionBar(
          selectedCount: selectedTracks.length,
          allStarred: allStarred,
          onAddToQueue: () async {
            await ctrl.enqueueManyTracks(
              selectedTracks.map((tr) => tr.path).toList(),
            );
            setState(() {
              _selectedIndices.clear();
              _selectionAnchor = null;
            });
          },
          onToggleStar: () async {
            await ctrl.setManyFavorites(
              selectedTracks.map((tr) => tr.id).toList(),
              !allStarred,
            );
          },
          onAddToPlaylist: () async {
            await showAddToPlaylistDialog(
              context: context,
              controller: ctrl,
              trackIds: selectedTracks.map((tr) => tr.id).toList(),
            );
          },
          onClear: () => setState(() {
            _selectedIndices.clear();
            _selectionAnchor = null;
          }),
        ),
      ],
    );
  }
}

class _SortableColumnHeader extends StatelessWidget {
  const _SortableColumnHeader({
    required this.label,
    required this.active,
    required this.ascending,
    required this.onTap,
    this.alignRight = false,
  });

  final String label;
  final bool active;
  final bool ascending;
  final VoidCallback onTap;
  final bool alignRight;

  @override
  Widget build(BuildContext context) {
    final color = active ? AppTheme.accent400 : AppTheme.zinc500;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Row(
          mainAxisAlignment:
              alignRight ? MainAxisAlignment.end : MainAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: color,
              ),
            ),
            if (active) ...[
              const SizedBox(width: 3),
              Icon(
                ascending ? AppIcons.chevronUp : AppIcons.chevronDown,
                size: 13,
                color: color,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrackRowSkeleton extends StatelessWidget {
  const _TrackRowSkeleton();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          t('Loading...'),
          style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc500),
        ),
      ),
    );
  }
}
