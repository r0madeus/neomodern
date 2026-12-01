import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Spotify-style right-swipe action on track rows that adds a track to the
/// queue with tactile rubber-band damping, haptic feedback at the trigger
/// threshold, and a smooth spring-back without dismissing the row.
class SwipeToQueueTile extends StatefulWidget {
  const SwipeToQueueTile({
    super.key,
    required this.child,
    required this.onAddToQueue,
    this.enabled = true,
    this.showFeedback = true,
    this.triggerThreshold = 68.0,
    this.maxExtent = 104.0,
  });

  final Widget child;
  final FutureOr<void> Function() onAddToQueue;
  final bool enabled;
  final bool showFeedback;
  final double triggerThreshold;
  final double maxExtent;

  @override
  State<SwipeToQueueTile> createState() => _SwipeToQueueTileState();
}

class _SwipeToQueueTileState extends State<SwipeToQueueTile>
    with SingleTickerProviderStateMixin {
  late final AnimationController _snapCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<double>? _snapAnim;

  double _rawDx = 0.0;
  double _offset = 0.0;
  bool _armed = false;
  bool _ignoreDrag = false;

  @override
  void initState() {
    super.initState();
    _snapCtrl.addListener(() {
      if (_snapAnim != null && mounted) {
        setState(() => _offset = _snapAnim!.value);
      }
    });
  }

  @override
  void dispose() {
    _snapCtrl.dispose();
    super.dispose();
  }

  double _dampedOffset(double raw) {
    if (raw <= 0) return 0;
    final t = widget.triggerThreshold;
    if (raw <= t) return raw;
    return (t + (raw - t) * 0.25).clamp(0.0, widget.maxExtent);
  }

  void _onDragStart(DragStartDetails details) {
    // Yield left-edge swipes (< 24px) to MobileSheetRoute back navigation.
    if (!widget.enabled || details.globalPosition.dx < 24.0) {
      _ignoreDrag = true;
      return;
    }
    _ignoreDrag = false;
    _snapCtrl.stop();
    _rawDx = _offset;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_ignoreDrag) return;
    _rawDx = (_rawDx + details.delta.dx).clamp(0.0, widget.maxExtent * 2.5);
    final nextOffset = _dampedOffset(_rawDx);
    final nowArmed = nextOffset >= widget.triggerThreshold;
    if (nowArmed && !_armed) {
      HapticFeedback.mediumImpact();
    }
    setState(() {
      _offset = nextOffset;
      _armed = nowArmed;
    });
  }

  void _finishDrag() {
    if (_ignoreDrag) return;
    final shouldTrigger = _armed;
    _armed = false;
    _rawDx = 0.0;

    if (_offset > 0) {
      _snapAnim = Tween<double>(begin: _offset, end: 0.0).animate(
        CurvedAnimation(parent: _snapCtrl, curve: Curves.easeOutCubic),
      );
      _snapCtrl.forward(from: 0.0);
    }

    if (shouldTrigger) {
      final res = widget.onAddToQueue();
      if (res is Future) {
        unawaited(res);
      }
      if (widget.showFeedback && mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger != null) {
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              content: Text(t('Added to queue')),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(milliseconds: 1400),
              width: 220,
            ),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;

    final progress = (_offset / widget.triggerThreshold).clamp(0.0, 1.0);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: (_) => _finishDrag(),
      onHorizontalDragCancel: _finishDrag,
      child: ClipRect(
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (_offset > 0.5)
              Positioned.fill(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    width: _offset,
                    color: _armed
                        ? AppTheme.accent500
                        : AppTheme.accent500.withValues(
                            alpha: 0.55 + (0.35 * progress),
                          ),
                    alignment: Alignment.center,
                    child: AnimatedScale(
                      scale: _armed ? 1.15 : (0.75 + 0.25 * progress),
                      duration: const Duration(milliseconds: 120),
                      curve: Curves.easeOutBack,
                      child: const Icon(
                        Icons.playlist_add_rounded,
                        size: 24,
                        color: AppTheme.zinc950,
                      ),
                    ),
                  ),
                ),
              ),
            Transform.translate(
              offset: Offset(_offset, 0),
              child: widget.child,
            ),
          ],
        ),
      ),
    );
  }
}

/// Spotify-style left-swipe action on queue rows that removes a track from
/// the queue with a vivid red trash panel and haptic threshold feedback.
class SwipeToRemoveTile extends StatefulWidget {
  const SwipeToRemoveTile({
    super.key,
    required this.dismissKey,
    required this.child,
    required this.onRemove,
  });

  final Key dismissKey;
  final Widget child;
  final VoidCallback onRemove;

  @override
  State<SwipeToRemoveTile> createState() => _SwipeToRemoveTileState();
}

class _SwipeToRemoveTileState extends State<SwipeToRemoveTile> {
  bool _reached = false;

  @override
  Widget build(BuildContext context) {
    return Dismissible(
      key: widget.dismissKey,
      direction: DismissDirection.endToStart,
      dismissThresholds: const {DismissDirection.endToStart: 0.28},
      onUpdate: (details) {
        if (details.reached && !_reached) {
          _reached = true;
          HapticFeedback.mediumImpact();
        } else if (!details.reached && _reached) {
          _reached = false;
        }
      },
      onDismissed: (_) => widget.onRemove(),
      background: const SizedBox.shrink(),
      secondaryBackground: Container(
        color: AppTheme.danger,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: const Icon(
          AppIcons.delete,
          size: 22,
          color: AppTheme.zinc950,
        ),
      ),
      child: widget.child,
    );
  }
}
