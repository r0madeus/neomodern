import 'package:material_ui/material_ui.dart';

import '../../i18n/strings.dart';
import '../../state/player_controller.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_theme.dart';

/// Compact header button that toggles [LyricsTimingPill].
///
/// Shows a quiet timer icon when offset is zero, or a subtle monospace badge
/// (`+0.5s`, `-0.25s`) while a temporary per-track offset is active.
class LyricsTimingTrigger extends StatelessWidget {
  const LyricsTimingTrigger({
    super.key,
    required this.offsetMs,
    required this.expanded,
    required this.onTap,
    this.iconSize = 17,
    this.compact = true,
  });

  final int offsetMs;
  final bool expanded;
  final VoidCallback onTap;
  final double iconSize;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final hasOffset = offsetMs != 0;
    if (!hasOffset && !expanded) {
      return IconButton(
        tooltip: t('Lyrics timing'),
        visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
        padding: compact ? EdgeInsets.zero : const EdgeInsets.all(10),
        constraints: compact
            ? const BoxConstraints(minWidth: 28, minHeight: 28)
            : const BoxConstraints(minWidth: 40, minHeight: 40),
        icon: Icon(
          AppIcons.timer,
          size: iconSize,
          color: Colors.white.withValues(alpha: 0.80),
        ),
        onPressed: onTap,
      );
    }

    return Tooltip(
      message: t('Lyrics timing'),
      child: Material(
        color: Colors.white.withValues(alpha: expanded ? 0.22 : 0.14),
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: hasOffset ? 8 : 6,
              vertical: compact ? 4 : 6,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  AppIcons.timer,
                  size: compact ? 13 : 15,
                  color: Colors.white.withValues(alpha: 0.92),
                ),
                if (hasOffset) ...[
                  const SizedBox(width: 4),
                  Text(
                    PlayerController.formatLyricsOffset(offsetMs),
                    style: AppTheme.monoStyle(
                      fontSize: compact ? 11 : 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Sleek, expandable frosted pill for per-track lyrics timing adjustment.
///
/// Positive steps shift lyrics earlier (`+0.25s`); negative steps delay them
/// (`-0.25s`). Tapping the center value resets the offset to `0.0s`.
class LyricsTimingPill extends StatelessWidget {
  const LyricsTimingPill({
    super.key,
    required this.visible,
    required this.offsetMs,
    required this.onAdjustMs,
    required this.onReset,
    this.stepMs = 250,
    this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 8),
  });

  final bool visible;
  final int offsetMs;
  final ValueChanged<int> onAdjustMs;
  final VoidCallback onReset;
  final int stepMs;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: visible
          ? Padding(
              padding: padding,
              child: Center(
                child: Container(
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _StepButton(
                        tooltip: t('Lyrics later'),
                        icon: AppIcons.minus,
                        onTap: () => onAdjustMs(-stepMs),
                      ),
                      Tooltip(
                        message: t('Reset timing'),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                          onTap: offsetMs != 0 ? onReset : null,
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 62),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              PlayerController.formatLyricsOffset(offsetMs),
                              style: AppTheme.monoStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: offsetMs == 0
                                    ? Colors.white.withValues(alpha: 0.72)
                                    : Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                      _StepButton(
                        tooltip: t('Lyrics earlier'),
                        icon: AppIcons.plus,
                        onTap: () => onAdjustMs(stepMs),
                      ),
                    ],
                  ),
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppTheme.radiusXs),
        onTap: onTap,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            icon,
            size: 14,
            color: Colors.white.withValues(alpha: 0.90),
          ),
        ),
      ),
    );
  }
}
