import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';

Future<void> showPartyGuestSheet(
  BuildContext context,
  PlayerController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => PartyGuestSheet(controller: controller),
  );
}

class PartyGuestSheet extends StatefulWidget {
  const PartyGuestSheet({super.key, required this.controller});

  final PlayerController controller;

  @override
  State<PartyGuestSheet> createState() => _PartyGuestSheetState();
}

enum _PartySearchMode { hostLibrary, online, myDevice }

class _PartyGuestSheetState extends State<PartyGuestSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _debounce;
  _PartySearchMode _mode = _PartySearchMode.hostLibrary;
  UiPartySearchPage? _results;
  List<UiPartyOnlineTrack>? _onlineResults;
  List<UiTrackRow>? _localResults;
  bool _searching = false;
  int? _addingId;
  String? _addingOnlineKey;
  int? _uploadingId;
  String? _feedback;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _setMode(_PartySearchMode next) {
    if (_mode == next) return;
    setState(() {
      _mode = next;
      _results = null;
      _onlineResults = null;
      _localResults = null;
      _error = null;
      _feedback = null;
    });
    final q = _searchCtrl.text.trim();
    if (q.isNotEmpty) {
      unawaited(_runSearch(q));
    }
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final q = value.trim();
    if (q.isEmpty) {
      setState(() {
        _results = null;
        _onlineResults = null;
        _localResults = null;
        _searching = false;
        _error = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () {
      unawaited(_runSearch(q));
    });
  }

  Future<void> _runSearch(String q) async {
    final mode = _mode;
    setState(() {
      _searching = true;
      _error = null;
    });
    if (mode == _PartySearchMode.hostLibrary) {
      final page =
          await widget.controller.searchPartyGuest(q, offset: 0, limit: 30);
      if (!mounted || _mode != mode) return;
      setState(() {
        _searching = false;
        _results = page;
        if (page == null) {
          _error = friendlyErrorMessage(
            widget.controller.lastError ?? t('Search failed'),
          );
        }
      });
    } else if (mode == _PartySearchMode.online) {
      final items =
          await widget.controller.searchPartyGuestOnline(q, limit: 25);
      if (!mounted || _mode != mode) return;
      setState(() {
        _searching = false;
        _onlineResults = items;
        if (items == null) {
          _error = friendlyErrorMessage(
            widget.controller.lastError ?? t('Search failed'),
          );
        }
      });
    } else {
      final items = await widget.controller.searchTracks(q, limit: 25);
      if (!mounted || _mode != mode) return;
      setState(() {
        _searching = false;
        _localResults = items;
      });
    }
  }

  Future<void> _addTrack(UiPartySearchTrack track) async {
    setState(() {
      _addingId = track.trackId;
      _error = null;
      _feedback = null;
    });
    final err = await widget.controller.addPartyGuestTrack(track.trackId);
    if (!mounted) return;
    setState(() {
      _addingId = null;
      if (err == null) {
        _feedback =
            t('Added "{title}" to the host queue', {'title': track.title});
      } else {
        _error = friendlyErrorMessage(err);
      }
    });
  }

  Future<void> _addOnlineTrack(UiPartyOnlineTrack track) async {
    final key = '${track.sourceId}:${track.externalId}';
    setState(() {
      _addingOnlineKey = key;
      _error = null;
      _feedback = null;
    });
    final err = await widget.controller.addPartyGuestOnlineTrack(track);
    if (!mounted) return;
    setState(() {
      _addingOnlineKey = null;
      if (err == null) {
        _feedback =
            t('Added "{title}" to the host queue', {'title': track.title});
      } else {
        _error = friendlyErrorMessage(err);
      }
    });
  }

  Future<void> _uploadLocalTrack(UiTrackRow track) async {
    final id = track.id.toInt();
    setState(() {
      _uploadingId = id;
      _error = null;
      _feedback = null;
    });
    final err = await widget.controller.uploadPartyGuestTrack(id);
    if (!mounted) return;
    setState(() {
      _uploadingId = null;
      if (err == null) {
        _feedback = t(
          'Sent "{title}" to the host queue',
          {'title': track.title},
        );
      } else {
        _error = friendlyErrorMessage(err);
      }
    });
  }

  String _searchHint() {
    switch (_mode) {
      case _PartySearchMode.hostLibrary:
        return t('Search host library to add tracks...');
      case _PartySearchMode.online:
        return t('Search online tracks via host...');
      case _PartySearchMode.myDevice:
        return t('Search your library to send to host...');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sheetHeight = MediaQuery.sizeOf(context).height * 0.86;
    return Container(
      height: sheetHeight,
      decoration: const BoxDecoration(
        color: AppTheme.zinc900,
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppTheme.radiusSm)),
        border: Border(top: BorderSide(color: AppTheme.zinc800)),
      ),
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final status = widget.controller.partyGuestStatus;
            final state = widget.controller.partyGuestState;
            final hostName = state?.hostName ?? status?.hostName ?? t('Host');

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(top: 10, bottom: 8),
                    decoration: BoxDecoration(
                      color: AppTheme.zinc600,
                      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t('Party Queue · {host}', {'host': hostName}),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.displayStyle(
                                fontSize: 18,
                                color: AppTheme.zinc100,
                              ),
                            ),
                            if (state?.listenTogether == true)
                              Text(
                                t('Listen Together active — playback synced with host'),
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AppTheme.accent400,
                                ),
                              ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          await widget.controller.leavePartyGuest();
                          if (context.mounted) Navigator.of(context).pop();
                        },
                        child: Text(
                          t('Leave'),
                          style: const TextStyle(color: AppTheme.danger),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(AppIcons.close, size: 18),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: AppTheme.zinc800),
                if (state?.nowPlaying != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                    color: AppTheme.zinc950,
                    child: Row(
                      children: [
                        Icon(
                          state!.playing ? AppIcons.play : AppIcons.pause,
                          size: 16,
                          color: AppTheme.accent500,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                state.nowPlaying!.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.zinc100,
                                ),
                              ),
                              Text(
                                state.nowPlaying!.artist,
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
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _ModeChip(
                          label: t('Host Library'),
                          icon: AppIcons.library,
                          active: _mode == _PartySearchMode.hostLibrary,
                          onTap: () => _setMode(_PartySearchMode.hostLibrary),
                        ),
                        const SizedBox(width: 8),
                        _ModeChip(
                          label: t('Online'),
                          icon: AppIcons.sources,
                          active: _mode == _PartySearchMode.online,
                          onTap: () => _setMode(_PartySearchMode.online),
                        ),
                        const SizedBox(width: 8),
                        _ModeChip(
                          label: t('My Device'),
                          icon: AppIcons.upload,
                          active: _mode == _PartySearchMode.myDevice,
                          onTap: () => _setMode(_PartySearchMode.myDevice),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: _onQueryChanged,
                    onSubmitted: (v) {
                      if (v.trim().isNotEmpty) unawaited(_runSearch(v.trim()));
                    },
                    decoration: InputDecoration(
                      prefixIcon: const Icon(AppIcons.search, size: 18),
                      hintText: _searchHint(),
                      isDense: true,
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(AppIcons.close, size: 16),
                              onPressed: () {
                                _searchCtrl.clear();
                                _onQueryChanged('');
                              },
                            )
                          : null,
                    ),
                  ),
                ),
                if (_feedback != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                    child: Text(
                      _feedback!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.accent400,
                      ),
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.danger,
                      ),
                    ),
                  ),
                Expanded(
                  child: _searching
                      ? const Center(child: CircularProgressIndicator())
                      : _mode == _PartySearchMode.hostLibrary &&
                              _results != null
                          ? _buildSearchResults(_results!)
                          : _mode == _PartySearchMode.online &&
                                  _onlineResults != null
                              ? _buildOnlineResults(_onlineResults!)
                              : _mode == _PartySearchMode.myDevice &&
                                      _localResults != null
                                  ? _buildLocalResults(_localResults!)
                                  : _buildUpNext(state),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildSearchResults(UiPartySearchPage page) {
    if (page.items.isEmpty) {
      return Center(
        child: Text(
          t('No matching tracks on host'),
          style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
      itemCount: page.items.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.zinc800),
      itemBuilder: (_, i) {
        final item = page.items[i];
        final busy = _addingId == item.trackId;
        return ListTile(
          dense: true,
          title: Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc100),
          ),
          subtitle: Text(
            [item.artist, if (item.album.isNotEmpty) item.album].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
          ),
          trailing: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  tooltip: t('Add to queue'),
                  onPressed: () => _addTrack(item),
                  icon: const Icon(
                    AppIcons.plus,
                    size: 18,
                    color: AppTheme.accent500,
                  ),
                ),
        );
      },
    );
  }

  Widget _buildOnlineResults(List<UiPartyOnlineTrack> items) {
    if (items.isEmpty) {
      return Center(
        child: Text(
          t('No online tracks found'),
          style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
      itemCount: items.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.zinc800),
      itemBuilder: (_, i) {
        final item = items[i];
        final key = '${item.sourceId}:${item.externalId}';
        final busy = _addingOnlineKey == key;
        return ListTile(
          dense: true,
          title: Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc100),
          ),
          subtitle: Text(
            [item.artist, if (item.album.isNotEmpty) item.album].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
          ),
          trailing: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  tooltip: t('Add to queue'),
                  onPressed: _addingOnlineKey != null
                      ? null
                      : () => _addOnlineTrack(item),
                  icon: const Icon(
                    AppIcons.plus,
                    size: 18,
                    color: AppTheme.accent500,
                  ),
                ),
        );
      },
    );
  }

  Widget _buildLocalResults(List<UiTrackRow> items) {
    if (items.isEmpty) {
      return Center(
        child: Text(
          t('No matching tracks on this device'),
          style: const TextStyle(fontSize: 13, color: AppTheme.zinc400),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
      itemCount: items.length,
      separatorBuilder: (_, _) =>
          const Divider(height: 1, color: AppTheme.zinc800),
      itemBuilder: (_, i) {
        final item = items[i];
        final id = item.id.toInt();
        final busy = _uploadingId == id;
        return ListTile(
          dense: true,
          title: Text(
            item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13.5, color: AppTheme.zinc100),
          ),
          subtitle: Text(
            [item.artist, if (item.album.isNotEmpty) item.album].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: AppTheme.zinc400),
          ),
          trailing: busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  tooltip: t('Send to host queue'),
                  onPressed: _uploadingId != null
                      ? null
                      : () => _uploadLocalTrack(item),
                  icon: const Icon(
                    AppIcons.upload,
                    size: 18,
                    color: AppTheme.accent500,
                  ),
                ),
        );
      },
    );
  }

  Widget _buildUpNext(UiPartyGuestState? state) {
    final upNext = state?.upNext ?? const <UiPartyUpNext>[];
    if (upNext.isEmpty) {
      return Center(
        child: Text(
          t('Host queue is empty. Search above to add tracks.'),
          style: const TextStyle(fontSize: 12.5, color: AppTheme.zinc400),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      itemCount: upNext.length + 1,
      separatorBuilder: (_, i) => i == 0
          ? const SizedBox(height: 6)
          : const Divider(height: 1, color: AppTheme.zinc800),
      itemBuilder: (_, i) {
        if (i == 0) {
          return Text(
            t('UP NEXT ON HOST'),
            style: AppTheme.monoStyle(fontSize: 10.5, color: AppTheme.zinc500),
          );
        }
        final item = upNext[i - 1];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: AppTheme.zinc100,
                      ),
                    ),
                    Text(
                      item.artist,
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
              if (item.addedBy != null && item.addedBy!.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc800,
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                  ),
                  child: Text(
                    item.addedBy!,
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppTheme.zinc300,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? AppTheme.accentMuted : AppTheme.zinc950,
      borderRadius: BorderRadius.circular(AppTheme.radiusXs),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(
              color: active ? AppTheme.accent500 : AppTheme.zinc800,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: active ? AppTheme.accent400 : AppTheme.zinc400,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: active ? AppTheme.zinc100 : AppTheme.zinc400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
