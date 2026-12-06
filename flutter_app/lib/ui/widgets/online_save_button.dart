import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/state/player_controller.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Stateful Save-to-Library button for online/streamed tracks in NowPlayingSheet
/// and PlayerBar.
///
/// Shows clear visual states (idle -> loading spinner -> green checkmark),
/// prevents duplicate saves, and displays a floating overlay toast that stays
/// visible even above full-screen modal sheets.
class OnlineSaveToLibraryButton extends StatefulWidget {
  const OnlineSaveToLibraryButton({
    super.key,
    required this.controller,
    required this.trackPath,
    required this.title,
    required this.artist,
    this.iconSize = 22,
    this.light = false,
    this.compact = false,
  });

  final PlayerController controller;
  final String trackPath;
  final String title;
  final String artist;
  final double iconSize;
  final bool light;
  final bool compact;

  @override
  State<OnlineSaveToLibraryButton> createState() =>
      _OnlineSaveToLibraryButtonState();
}

class _OnlineSaveToLibraryButtonState extends State<OnlineSaveToLibraryButton> {
  bool _saving = false;
  bool _saved = false;
  OverlayEntry? _toastEntry;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_syncSavedState());
  }

  @override
  void didUpdateWidget(covariant OnlineSaveToLibraryButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackPath != widget.trackPath ||
        oldWidget.title != widget.title) {
      _saving = false;
      _saved = false;
      unawaited(_syncSavedState());
    }
  }

  @override
  void dispose() {
    _dismissToast();
    super.dispose();
  }

  Future<void> _syncSavedState() async {
    final already = await widget.controller.isCurrentOnlineSaved();
    if (mounted && already != _saved) {
      setState(() => _saved = already);
    }
  }

  void _dismissToast() {
    _toastTimer?.cancel();
    _toastTimer = null;
    _toastEntry?.remove();
    _toastEntry = null;
  }

  void _showOverlayToast(String message, {bool success = false}) {
    if (!mounted) return;
    _dismissToast();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    final entry = OverlayEntry(
      builder: (ctx) {
        final topInset = MediaQuery.paddingOf(ctx).top;
        return Positioned(
          top: topInset + 16,
          left: 24,
          right: 24,
          child: IgnorePointer(
            child: Center(
              child: Material(
                color: Colors.transparent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.zinc900.withValues(alpha: 0.96),
                    borderRadius: BorderRadius.circular(AppTheme.radiusXs),
                    border: Border.all(
                      color: success
                          ? AppTheme.accent500.withAlpha(140)
                          : AppTheme.zinc700,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.45),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        success ? AppIcons.saveChecked : AppIcons.download,
                        size: 16,
                        color: success ? AppTheme.accent400 : AppTheme.zinc300,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: AppTheme.zinc100,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    overlay.insert(entry);
    _toastEntry = entry;
    _toastTimer = Timer(const Duration(milliseconds: 2200), _dismissToast);
  }

  Future<void> _onPressed() async {
    if (_saving) return;
    if (_saved) {
      _showOverlayToast(
        t('Already on device'),
        success: true,
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final savedPath = await widget.controller.saveCurrentOnlineToLibrary();
      if (!mounted) return;
      if (savedPath != null) {
        HapticFeedback.lightImpact();
        setState(() {
          _saved = true;
          _saving = false;
        });
        _showOverlayToast(
          t('Downloaded "{title}" to device', {'title': widget.title}),
          success: true,
        );
      } else {
        setState(() => _saving = false);
        _showOverlayToast(
          t('Still caching stream — try again in a moment.'),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _showOverlayToast(e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final baseColor = widget.light ? Colors.white : AppTheme.zinc300;
    final iconColor = _saved ? AppTheme.accent400 : baseColor;

    return IconButton(
      tooltip: _saved ? t('On device') : t('Download to device'),
      visualDensity:
          widget.compact ? VisualDensity.compact : VisualDensity.standard,
      padding: widget.compact ? EdgeInsets.zero : const EdgeInsets.all(8),
      constraints: widget.compact
          ? const BoxConstraints(minWidth: 28, minHeight: 28)
          : null,
      icon: _saving
          ? SizedBox(
              width: widget.iconSize - 4,
              height: widget.iconSize - 4,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: baseColor,
              ),
            )
          : AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: Icon(
                _saved ? AppIcons.saveChecked : AppIcons.download,
                key: ValueKey(_saved),
                size: widget.iconSize,
                color: iconColor,
              ),
            ),
      onPressed: _saving ? null : _onPressed,
    );
  }
}
