import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:neomodern/i18n/strings.dart';
import 'package:neomodern/theme/app_icons.dart';
import 'package:neomodern/theme/app_theme.dart';

/// Maps raw Rust/OS/network error strings into concise, human-readable messages
/// suitable for floating toast notifications.
String friendlyErrorMessage(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return t('Something went wrong. Please try again.');
  }
  final lower = trimmed.toLowerCase();

  if (lower.contains('offline mode') || lower.contains('network disabled')) {
    return t('Offline mode is enabled. Turn it off in Settings to use online features.');
  }
  if (lower.contains('connection refused') ||
      lower.contains('failed to connect') ||
      lower.contains('timed out') ||
      lower.contains('timeout')) {
    return t('Could not reach the server. Check your connection or address and try again.');
  }
  if (lower.contains('http 401') ||
      lower.contains('http 403') ||
      lower.contains('403 forbidden') ||
      lower.contains('unauthorized')) {
    return t('Access denied by the remote source (401/403). Check credentials or try again later.');
  }
  if (lower.contains('http 404') || lower.contains('not found')) {
    return t('The requested track or resource could not be found.');
  }
  if (lower.contains('permission denied') || lower.contains('access is denied')) {
    return t('Permission denied while accessing the file or folder.');
  }
  if (lower.contains('no such file') ||
      lower.contains('cannot find the file') ||
      lower.contains('does not exist')) {
    return t('Audio file could not be found on disk. Try rescanning your library.');
  }
  if (lower.contains('invalid backup') ||
      lower.contains('not a valid zip') ||
      lower.contains('zip archive')) {
    return t('The selected file is not a valid NeoModern backup archive.');
  }
  if (lower.contains('pairing') &&
      (lower.contains('expired') || lower.contains('invalid') || lower.contains('wrong'))) {
    return t('Pairing code is invalid or expired. Generate a new code on your computer.');
  }
  if (lower.contains('could not be loaded') || lower.contains('loading failed')) {
    return t('This track could not be played. The file or stream may be unavailable.');
  }

  // Strip verbose Rust panic / FRB wrapper prefixes if present.
  var clean = trimmed;
  const prefixes = [
    'AnyhowException(',
    'Exception: ',
    'Error: ',
    'PlatformException(',
  ];
  for (final p in prefixes) {
    if (clean.startsWith(p)) {
      clean = clean.substring(p.length);
      if (clean.endsWith(')')) {
        clean = clean.substring(0, clean.length - 1);
      }
      break;
    }
  }
  final firstLine = clean.split('\n').first.trim();
  return firstLine.length > 140 ? '${firstLine.substring(0, 137)}...' : firstLine;
}

/// Non-intrusive floating K30 error toast overlay that never pushes or crushes
/// the underlying layout and auto-dismisses after [duration].
class ErrorToastOverlay extends StatefulWidget {
  const ErrorToastOverlay({
    super.key,
    required this.message,
    required this.onDismiss,
    this.bottomOffset = 20,
    this.duration = const Duration(seconds: 6),
  });

  final String? message;
  final VoidCallback onDismiss;
  final double bottomOffset;
  final Duration duration;

  @override
  State<ErrorToastOverlay> createState() => _ErrorToastOverlayState();
}

class _ErrorToastOverlayState extends State<ErrorToastOverlay> {
  Timer? _timer;
  String? _lastScheduled;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant ErrorToastOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != oldWidget.message) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    final msg = widget.message;
    if (msg == null || msg.isEmpty) {
      _lastScheduled = null;
      return;
    }
    if (_lastScheduled == msg) return;
    _lastScheduled = msg;
    _timer = Timer(widget.duration, () {
      if (mounted && widget.message == msg) {
        widget.onDismiss();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final msg = widget.message;
    final visible = msg != null && msg.isNotEmpty;

    return Positioned(
      left: 16,
      right: 16,
      bottom: widget.bottomOffset,
      child: IgnorePointer(
        ignoring: !visible,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: AnimatedSlide(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            offset: visible ? Offset.zero : const Offset(0, 0.35),
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: visible ? 1.0 : 0.0,
              child: visible
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Material(
                        color: Colors.transparent,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                          decoration: BoxDecoration(
                            color: AppTheme.zinc900,
                            borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                            border: Border.all(
                              color: AppTheme.danger.withValues(alpha: 0.55),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.45),
                                blurRadius: 18,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                AppIcons.warning,
                                size: 17,
                                color: AppTheme.danger,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  friendlyErrorMessage(msg),
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    height: 1.35,
                                    color: AppTheme.zinc100,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                iconSize: 16,
                                padding: const EdgeInsets.all(6),
                                constraints: const BoxConstraints(
                                  minWidth: 28,
                                  minHeight: 28,
                                ),
                                color: AppTheme.zinc400,
                                icon: const Icon(AppIcons.close),
                                onPressed: widget.onDismiss,
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }
}
