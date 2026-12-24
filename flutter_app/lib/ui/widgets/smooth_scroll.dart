import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Application-wide scroll behavior enabling desktop drag & crisp scrollbars.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}

/// A [ScrollController] whose [ScrollPosition] intercepts discrete desktop
/// mouse-wheel [PointerScrollEvent]s and smoothly animates (`90ms`,
/// [Curves.easeOutCubic]) toward an accumulated target offset clamped to
/// `[minScrollExtent, maxScrollExtent]`. Kept short so wheel scrolling feels
/// crisp instead of trailing behind the input.
///
/// Trackpad and touch scrolling bypasses wheel smoothing and cancels any
/// in-flight wheel animation cleanly.
class SmoothScrollController extends ScrollController {
  SmoothScrollController({
    super.initialScrollOffset,
    super.keepScrollOffset,
    super.debugLabel,
    this.duration = const Duration(milliseconds: 90),
    this.curve = Curves.easeOutCubic,
  });

  final Duration duration;
  final Curve curve;

  PointerDeviceKind? _lastPointerSignalKind;

  /// Records the device kind of the most recent [PointerScrollEvent] so
  /// [_SmoothScrollPosition.pointerScroll] can distinguish mouse wheels from
  /// trackpad/touch pointer signals.
  void notifyPointerSignal(PointerScrollEvent event) {
    _lastPointerSignalKind = event.kind;
  }

  PointerDeviceKind? consumePointerSignalKind() {
    final kind = _lastPointerSignalKind;
    _lastPointerSignalKind = null;
    return kind;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _SmoothScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      debugLabel: debugLabel,
      controller: this,
    );
  }
}

class _SmoothScrollPosition extends ScrollPositionWithSingleContext {
  _SmoothScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.debugLabel,
    required this._controller,
  });

  final SmoothScrollController _controller;
  double _smoothTarget = 0.0;
  bool _isSmoothAnimating = false;
  bool _startingSmoothActivity = false;
  int _smoothGeneration = 0;

  @override
  void pointerScroll(double delta) {
    final kind = _controller.consumePointerSignalKind();
    if (delta == 0.0) {
      goBallistic(0.0);
      return;
    }

    // Preserve native instant handling for trackpad/touch pointer signals.
    if (kind != null && kind != PointerDeviceKind.mouse) {
      super.pointerScroll(delta);
      return;
    }

    final base = _isSmoothAnimating ? _smoothTarget : pixels;
    final target =
        (base + delta).clamp(minScrollExtent, maxScrollExtent).toDouble();
    if (target == pixels && !_isSmoothAnimating) {
      return;
    }

    _smoothTarget = target;
    _isSmoothAnimating = true;
    final gen = ++_smoothGeneration;

    _startingSmoothActivity = true;
    final future = animateTo(
      target,
      duration: _controller.duration,
      curve: _controller.curve,
    );
    _startingSmoothActivity = false;

    unawaited(
      future.whenComplete(() {
        if (_smoothGeneration == gen) {
          _isSmoothAnimating = false;
        }
      }),
    );
  }

  @override
  void beginActivity(ScrollActivity? newActivity) {
    if (!_startingSmoothActivity) {
      _isSmoothAnimating = false;
      _smoothGeneration++;
      _smoothTarget = hasPixels ? pixels : 0.0;
    }
    super.beginActivity(newActivity);
  }
}

/// Wraps a desktop scrollable view with [SmoothScrollController] wheel
/// smoothing and mouse/trackpad signal discrimination.
class SmoothScrollWrapper extends StatefulWidget {
  const SmoothScrollWrapper({
    super.key,
    this.controller,
    this.duration = const Duration(milliseconds: 90),
    this.curve = Curves.easeOutCubic,
    this.builder,
    this.child,
  }) : assert(builder != null || child != null);

  final SmoothScrollController? controller;
  final Duration duration;
  final Curve curve;
  final Widget Function(BuildContext context, ScrollController controller)?
      builder;
  final Widget? child;

  @override
  State<SmoothScrollWrapper> createState() => _SmoothScrollWrapperState();
}

class _SmoothScrollWrapperState extends State<SmoothScrollWrapper> {
  SmoothScrollController? _ownedController;

  SmoothScrollController get _effectiveController =>
      widget.controller ?? _ownedController!;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = SmoothScrollController(
        duration: widget.duration,
        curve: widget.curve,
      );
    }
  }

  @override
  void didUpdateWidget(covariant SmoothScrollWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != null && _ownedController != null) {
      _ownedController!.dispose();
      _ownedController = null;
    } else if (widget.controller == null && _ownedController == null) {
      _ownedController = SmoothScrollController(
        duration: widget.duration,
        curve: widget.curve,
      );
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _effectiveController;
    final content = widget.builder != null
        ? widget.builder!(context, ctrl)
        : widget.child!;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: (event) {
        if (event is PointerScrollEvent) {
          ctrl.notifyPointerSignal(event);
        }
      },
      child: content,
    );
  }
}

/// Mouse-friendly horizontal scroll container for desktop shelves and chip bars.
///
/// Supports:
/// - Native horizontal wheel / trackpad scroll (`scrollDelta.dx`)
/// - `Shift + Mouse Wheel` horizontal scrolling anywhere on desktop
/// - Direct vertical mouse wheel horizontal scrolling when
///   [wheelScrollsHorizontally] is `true` (ideal for single-line chip/tab bars)
/// - Hover-revealed left/right arrow buttons when content overflows on desktop
/// - Optional subtle interactive horizontal scrollbar
class DesktopHorizontalScroll extends StatefulWidget {
  const DesktopHorizontalScroll({
    super.key,
    required this.builder,
    this.controller,
    this.wheelScrollsHorizontally = false,
    this.showArrows = true,
    this.showScrollbar = true,
    this.arrowButtonSize = 30,
  });

  final Widget Function(BuildContext context, ScrollController controller)
      builder;
  final ScrollController? controller;
  final bool wheelScrollsHorizontally;
  final bool showArrows;
  final bool showScrollbar;
  final double arrowButtonSize;

  @override
  State<DesktopHorizontalScroll> createState() =>
      _DesktopHorizontalScrollState();
}

class _DesktopHorizontalScrollState extends State<DesktopHorizontalScroll> {
  ScrollController? _ownedController;
  bool _hovered = false;
  bool _canScrollLeft = false;
  bool _canScrollRight = false;

  ScrollController get _effectiveController =>
      widget.controller ?? _ownedController!;

  bool get _isDesktop => !Platform.isAndroid && !Platform.isIOS;

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownedController = ScrollController();
    }
    _effectiveController.addListener(_syncScrollEdges);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncScrollEdges());
  }

  @override
  void didUpdateWidget(covariant DesktopHorizontalScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      (oldWidget.controller ?? _ownedController)
          ?.removeListener(_syncScrollEdges);
      if (widget.controller != null && _ownedController != null) {
        _ownedController!.dispose();
        _ownedController = null;
      } else if (widget.controller == null && _ownedController == null) {
        _ownedController = ScrollController();
      }
      _effectiveController.addListener(_syncScrollEdges);
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncScrollEdges());
    }
  }

  @override
  void dispose() {
    _effectiveController.removeListener(_syncScrollEdges);
    _ownedController?.dispose();
    super.dispose();
  }

  void _syncScrollEdges() {
    if (!mounted || !_effectiveController.hasClients) return;
    final pos = _effectiveController.position;
    final left = pos.pixels > pos.minScrollExtent + 1.0;
    final right = pos.pixels < pos.maxScrollExtent - 1.0;
    if (left != _canScrollLeft || right != _canScrollRight) {
      setState(() {
        _canScrollLeft = left;
        _canScrollRight = right;
      });
    }
  }

  void _scrollBy(double delta) {
    if (!_effectiveController.hasClients) return;
    final pos = _effectiveController.position;
    final target = (pos.pixels + delta)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    if ((target - pos.pixels).abs() < 0.5) return;
    unawaited(
      _effectiveController.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!_isDesktop || event is! PointerScrollEvent) return;
    if (!_effectiveController.hasClients) return;
    final pos = _effectiveController.position;
    if (pos.maxScrollExtent <= pos.minScrollExtent) return;

    final shiftHeld = HardwareKeyboard.instance.isShiftPressed;
    double delta = 0.0;
    if (event.scrollDelta.dx != 0.0) {
      delta = event.scrollDelta.dx;
    } else if (event.scrollDelta.dy != 0.0 &&
        (shiftHeld || widget.wheelScrollsHorizontally)) {
      delta = event.scrollDelta.dy;
    }
    if (delta == 0.0) return;

    final target = (pos.pixels + delta)
        .clamp(pos.minScrollExtent, pos.maxScrollExtent)
        .toDouble();
    if (target == pos.pixels) return;

    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!_effectiveController.hasClients) return;
      _effectiveController.jumpTo(target);
    });
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _effectiveController;
    Widget content = widget.builder(context, ctrl);

    if (!_isDesktop) {
      return content;
    }

    if (widget.showScrollbar) {
      content = Scrollbar(
        controller: ctrl,
        thumbVisibility: false,
        interactive: true,
        child: content,
      );
    }

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (_) {
        _syncScrollEdges();
        return false;
      },
      child: MouseRegion(
        onEnter: (_) {
          _syncScrollEdges();
          if (!_hovered) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (_hovered) setState(() => _hovered = false);
        },
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerSignal: _handlePointerSignal,
          child: Stack(
            alignment: Alignment.center,
            children: [
              content,
              if (widget.showArrows && _canScrollLeft)
                Positioned(
                  left: 4,
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 140),
                    child: IgnorePointer(
                      ignoring: !_hovered,
                      child: _HorizontalArrowButton(
                        icon: AppIcons.chevronLeft,
                        size: widget.arrowButtonSize,
                        onTap: () {
                          final step = math.max<double>(
                            180.0,
                            (ctrl.hasClients
                                    ? ctrl.position.viewportDimension * 0.72
                                    : 260.0),
                          );
                          _scrollBy(-step);
                        },
                      ),
                    ),
                  ),
                ),
              if (widget.showArrows && _canScrollRight)
                Positioned(
                  right: 4,
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 140),
                    child: IgnorePointer(
                      ignoring: !_hovered,
                      child: _HorizontalArrowButton(
                        icon: AppIcons.chevronRight,
                        size: widget.arrowButtonSize,
                        onTap: () {
                          final step = math.max<double>(
                            180.0,
                            (ctrl.hasClients
                                    ? ctrl.position.viewportDimension * 0.72
                                    : 260.0),
                          );
                          _scrollBy(step);
                        },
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

class _HorizontalArrowButton extends StatefulWidget {
  const _HorizontalArrowButton({
    required this.icon,
    required this.size,
    required this.onTap,
  });

  final IconData icon;
  final double size;
  final VoidCallback onTap;

  @override
  State<_HorizontalArrowButton> createState() => _HorizontalArrowButtonState();
}

class _HorizontalArrowButtonState extends State<_HorizontalArrowButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: _hovered
                ? AppTheme.zinc800
                : AppTheme.zinc950.withValues(alpha: 0.90),
            borderRadius: BorderRadius.circular(AppTheme.radiusXs),
            border: Border.all(
              color: _hovered ? AppTheme.hairlineStrong : AppTheme.hairline,
            ),
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: widget.size * 0.56,
            color: AppTheme.editorialPaper,
          ),
        ),
      ),
    );
  }
}
