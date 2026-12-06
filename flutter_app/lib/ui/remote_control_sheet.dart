import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';
import 'package:neomodern/ui/widgets/error_toast.dart';

Future<void> showRemoteControlSheet(
  BuildContext context,
  PlayerController controller,
  String peerName,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => RemoteControlSheet(
      controller: controller,
      peerName: peerName,
    ),
  );
}

class RemoteControlSheet extends StatefulWidget {
  const RemoteControlSheet({
    super.key,
    required this.controller,
    required this.peerName,
  });

  final PlayerController controller;
  final String peerName;

  @override
  State<RemoteControlSheet> createState() => _RemoteControlSheetState();
}

class _RemoteControlSheetState extends State<RemoteControlSheet> {
  UiRemoteQueuePage? _queuePage;
  bool _loadingQueue = false;
  double? _dragSeek;
  double? _dragVolume;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadQueue());
  }

  Future<void> _loadQueue() async {
    setState(() => _loadingQueue = true);
    final page = await widget.controller.fetchRemoteQueuePage(
      offset: 0,
      limit: 40,
      upNext: true,
    );
    if (!mounted) return;
    setState(() {
      _queuePage = page;
      _loadingQueue = false;
    });
  }

  Future<void> _send(
    String kind, {
    double? seconds,
    double? percent,
    bool? on,
    String? repeatMode,
    int? index,
    BigInt? queueVersion,
  }) async {
    final err = await widget.controller.sendRemoteCommand(
      kind,
      seconds: seconds,
      percent: percent,
      on: on,
      repeatMode: repeatMode,
      index: index,
      queueVersion: queueVersion,
    );
    if (!mounted) return;
    setState(() => _error = err == null ? null : friendlyErrorMessage(err));
    if (err == null && (kind == 'next' || kind == 'previous' || kind == 'playIndex')) {
      unawaited(_loadQueue());
    }
  }

  String _nextRepeat(String current) {
    switch (current) {
      case 'off':
        return 'all';
      case 'all':
        return 'one';
      default:
        return 'off';
    }
  }

  String _fmt(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final sheetHeight = MediaQuery.sizeOf(context).height * 0.82;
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
            final state = widget.controller.remoteState;
            final current = state?.current;
            final playing = state?.status == 'playing';
            final duration = current?.duration ?? 0.0;
            final pos = (_dragSeek ?? state?.position ?? 0.0)
                .clamp(0.0, duration > 0 ? duration : 1.0);
            final vol = (_dragVolume ?? state?.volume ?? 100.0).clamp(0.0, 100.0);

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
                      const Icon(
                        Icons.computer_rounded,
                        size: 18,
                        color: AppTheme.accent500,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          t('Remote: {name}', {'name': widget.peerName}),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.displayStyle(
                            fontSize: 18,
                            color: AppTheme.zinc100,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: t('Refresh'),
                        onPressed: _loadQueue,
                        icon: const Icon(AppIcons.refresh, size: 18),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(AppIcons.close, size: 18),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: AppTheme.zinc800),
                if (state == null)
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          t('Waiting for playback state from {name}...', {
                            'name': widget.peerName,
                          }),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppTheme.zinc400),
                        ),
                      ),
                    ),
                  )
                else ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          current?.title.isNotEmpty == true
                              ? current!.title
                              : t('Nothing playing'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.displayStyle(
                            fontSize: 20,
                            color: AppTheme.zinc100,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          current != null
                              ? [
                                  if (current.artist.isNotEmpty) current.artist,
                                  if (current.album.isNotEmpty) current.album,
                                ].join(' · ')
                              : t('Computer player is stopped'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppTheme.zinc400,
                          ),
                        ),
                        const SizedBox(height: 12),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                          ),
                          child: Slider(
                            value: pos,
                            min: 0,
                            max: duration > 0 ? duration : 1,
                            activeColor: AppTheme.accent500,
                            inactiveColor: AppTheme.zinc800,
                            onChanged: duration > 0
                                ? (v) => setState(() => _dragSeek = v)
                                : null,
                            onChangeEnd: duration > 0
                                ? (v) {
                                    setState(() => _dragSeek = null);
                                    unawaited(_send('seek', seconds: v));
                                  }
                                : null,
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _fmt(pos),
                              style: AppTheme.monoStyle(
                                fontSize: 11,
                                color: AppTheme.zinc400,
                              ),
                            ),
                            Text(
                              _fmt(duration),
                              style: AppTheme.monoStyle(
                                fontSize: 11,
                                color: AppTheme.zinc400,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            IconButton(
                              tooltip: t('Shuffle'),
                              onPressed: () =>
                                  _send('setShuffle', on: !state.shuffle),
                              icon: Icon(
                                AppIcons.shuffle,
                                size: 20,
                                color: state.shuffle
                                    ? AppTheme.accent500
                                    : AppTheme.zinc400,
                              ),
                            ),
                            IconButton(
                              tooltip: t('Previous'),
                              onPressed: () => _send('previous'),
                              icon: const Icon(AppIcons.previous, size: 26),
                            ),
                            FilledButton(
                              onPressed: () => _send('togglePause'),
                              style: FilledButton.styleFrom(
                                backgroundColor: AppTheme.accent500,
                                foregroundColor: AppTheme.zinc950,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppTheme.radiusXs)),
                                padding: const EdgeInsets.all(14),
                              ),
                              child: Icon(
                                playing ? AppIcons.pause : AppIcons.play,
                                size: 24,
                              ),
                            ),
                            IconButton(
                              tooltip: t('Next'),
                              onPressed: () => _send('next'),
                              icon: const Icon(AppIcons.next, size: 26),
                            ),
                            IconButton(
                              tooltip: t('Repeat'),
                              onPressed: () => _send(
                                'setRepeat',
                                repeatMode: _nextRepeat(state.repeat),
                              ),
                              icon: Icon(
                                state.repeat == 'one'
                                    ? AppIcons.repeatOne
                                    : AppIcons.repeat,
                                size: 20,
                                color: state.repeat != 'off'
                                    ? AppTheme.accent500
                                    : AppTheme.zinc400,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Icon(
                              AppIcons.volumeHigh,
                              size: 16,
                              color: AppTheme.zinc400,
                            ),
                            Expanded(
                              child: Slider(
                                value: vol,
                                min: 0,
                                max: 100,
                                activeColor: AppTheme.zinc200,
                                inactiveColor: AppTheme.zinc800,
                                onChanged: (v) =>
                                    setState(() => _dragVolume = v),
                                onChangeEnd: (v) {
                                  setState(() => _dragVolume = null);
                                  unawaited(_send('setVolume', percent: v));
                                },
                              ),
                            ),
                            SizedBox(
                              width: 38,
                              child: Text(
                                '${vol.round()}%',
                                textAlign: TextAlign.end,
                                style: AppTheme.monoStyle(
                                  fontSize: 11,
                                  color: AppTheme.zinc400,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            _error!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.danger,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: AppTheme.zinc800),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                    child: Row(
                      children: [
                        Text(
                          t('UP NEXT'),
                          style: AppTheme.monoStyle(
                            fontSize: 10.5,
                            color: AppTheme.zinc500,
                          ),
                        ),
                        const Spacer(),
                        if (_loadingQueue)
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _queuePage == null || _queuePage!.entries.isEmpty
                        ? Center(
                            child: Text(
                              t('Queue is empty'),
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppTheme.zinc500,
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                            itemCount: _queuePage!.entries.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1, color: AppTheme.zinc800),
                            itemBuilder: (_, i) {
                              final entry = _queuePage!.entries[i];
                              return ListTile(
                                dense: true,
                                title: Text(
                                  entry.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    color: AppTheme.zinc100,
                                  ),
                                ),
                                subtitle: Text(
                                  entry.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppTheme.zinc400,
                                  ),
                                ),
                                trailing: const Icon(
                                  AppIcons.play,
                                  size: 16,
                                  color: AppTheme.zinc400,
                                ),
                                onTap: () => _send(
                                  'playIndex',
                                  index: entry.index,
                                  queueVersion: _queuePage!.queueVersion,
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
