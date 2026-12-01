import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/src/rust/api/neomodern.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Compact overflow menu (`Play next` / `Add to queue`) for external source and
/// online search/album tracks.
class OnlineTrackQueueMenu extends StatelessWidget {
  const OnlineTrackQueueMenu.external({
    super.key,
    required this.controller,
    required UiExternalTrack track,
    this.iconSize = 18,
  })  : _externalTrack = track,
        _onlineTrack = null;

  const OnlineTrackQueueMenu.online({
    super.key,
    required this.controller,
    required UiOnlineTrack track,
    this.iconSize = 18,
  })  : _externalTrack = null,
        _onlineTrack = track;

  final PlayerController controller;
  final UiExternalTrack? _externalTrack;
  final UiOnlineTrack? _onlineTrack;
  final double iconSize;

  Future<void> _handle(BuildContext context, bool playNext) async {
    final bool ok;
    if (_externalTrack != null) {
      ok = await controller.enqueueExternalTrack(
        _externalTrack,
        playNext: playNext,
      );
    } else if (_onlineTrack != null) {
      ok = await controller.enqueueOnlineTrack(
        _onlineTrack,
        playNext: playNext,
      );
    } else {
      ok = false;
    }
    if (!context.mounted) return;
    if (ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            playNext ? t('Playing next') : t('Added to queue'),
          ),
          behavior: SnackBarBehavior.floating,
          width: 240,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: t('Add to queue'),
      color: AppTheme.zinc900,
      padding: EdgeInsets.zero,
      icon: Icon(
        AppIcons.more,
        size: iconSize,
        color: AppTheme.zinc400,
      ),
      onSelected: (value) {
        if (value == 'next') {
          _handle(context, true);
        } else if (value == 'queue') {
          _handle(context, false);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem<String>(
          value: 'next',
          child: Row(
            children: [
              const Icon(AppIcons.play, size: 16, color: AppTheme.zinc200),
              const SizedBox(width: 10),
              Text(t('Play next')),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'queue',
          child: Row(
            children: [
              const Icon(AppIcons.queue, size: 16, color: AppTheme.zinc200),
              const SizedBox(width: 10),
              Text(t('Add to queue')),
            ],
          ),
        ),
      ],
    );
  }
}
